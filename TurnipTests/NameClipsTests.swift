import AVFoundation
import XCTest
@testable import Turnip

@MainActor
final class NameClipsTests: XCTestCase {
    private let fullFrame = NormalizedRect(minX: 0, maxX: 1, minY: 0, maxY: 1)

    private func item(_ start: TimeInterval, person: Int? = nil, names: [ClipName] = []) -> ClipListItem {
        ClipListItem(
            window: TrickWindow(startTime: start, endTime: start + 1), cropRect: fullFrame, personID: person,
            names: names, isAutoDetected: true)
    }

    private func viewModel(
        _ items: [ClipListItem], poseFrames: [PoseFrameResult] = [], contributes: Bool = false,
        exportFails: Bool = false, offerContributing: @escaping OfferContributing = { false }
    ) -> ClipListViewModel {
        ClipListViewModel(
            items: items, poseFrames: poseFrames, asset: AVURLAsset(url: URL(fileURLWithPath: "/dev/null")),
            assetIdentifier: "asset-1", duration: 10,
            exportClip: { _, _, _, _ in
                if exportFails { throw ClipSaveError.exportFailed(reason: "test") }
                return URL(fileURLWithPath: "/tmp/fake.mp4")
            },
            saveToPhotos: { url, _ in url.lastPathComponent }, recordSaved: { _ in [] },
            offerContributing: offerContributing,
            makeDirectory: {
                FileManager.default.temporaryDirectory.appendingPathComponent("turnip-test-\(UUID().uuidString)")
            },
            settingsProvider: { TurnipSettings(contributesClips: contributes) },
            announce: { _ in }, announceAfterScreenChange: { _ in })
    }

    private func names(_ model: ClipListViewModel, _ index: Int) -> [ClipName] {
        model.clipsToName[index].names
    }

    func testNamesAreTrimmedAndKeptOncePerClipInAnyCase() {
        let model = viewModel([item(1)])
        let id = model.clipsToName[0].id
        model.addName("  Gainer ", origin: .typed, to: id)
        model.addName("gainer", origin: .vocabulary, to: id)
        model.addName("   ", origin: .typed, to: id)
        model.addName("cork", origin: .vocabulary, to: id)
        XCTAssertEqual(names(model, 0), [
            ClipName(name: "Gainer", origin: .typed), ClipName(name: "cork", origin: .vocabulary)
        ])
    }

    /// "Did you mean" puts the vocabulary's spelling where the typed name was, as a pick.
    func testACorrectionReplacesTheTypedNameInPlace() {
        let typed = ClipName(name: "gainr", origin: .typed)
        let model = viewModel([item(1, names: [ClipName(name: "hook", origin: .typed), typed])])
        model.replaceName(typed, with: "gainer", in: model.clipsToName[0].id)
        XCTAssertEqual(names(model, 0), [
            ClipName(name: "hook", origin: .typed), ClipName(name: "gainer", origin: .vocabulary)
        ])
    }

    /// The first clip's choice carries to the person's later clips that still read as it did; a
    /// clip already set apart, and another person's clips, keep theirs.
    func testWhoIsInItCarriesFromAPersonsFirstClip() {
        let model = viewModel([item(1, person: 1), item(3, person: 1), item(5, person: 1), item(7, person: 2)])
        let clips = model.clipsToName
        model.setIsMe(false, for: clips[1].id)
        XCTAssertEqual(model.clipsToName.map(\.isMe), [true, false, true, true])

        model.setIsMe(false, for: clips[0].id)
        XCTAssertEqual(model.clipsToName.map(\.isMe), [false, false, false, true])
    }

    func testNamesUsedOnTheVideoComeOnceInTheOrderGiven() {
        let model = viewModel([
            item(1, names: [ClipName(name: "cork", origin: .typed), ClipName(name: "hook", origin: .typed)]),
            item(3, names: [ClipName(name: "Cork", origin: .typed), ClipName(name: "gainer", origin: .typed)])
        ])
        XCTAssertEqual(model.namesUsedOnVideo, ["cork", "hook", "gainer"])
    }

    /// An editor commit keeps the names; a retrim makes the window the user's, not detection's.
    func testEditorCommitsKeepNamesAndARetrimClearsAutoDetected() {
        let model = viewModel([item(1, names: [ClipName(name: "cork", origin: .typed)])])
        let clip = model.clipsToName[0]
        let unchanged = ClipEditorResult(window: clip.window, cropRect: clip.cropRect, followCrop: clip.followCrop)
        model.applyEditorResult(unchanged, to: clip.id)
        XCTAssertTrue(model.clipsToName[0].isAutoDetected)
        XCTAssertEqual(names(model, 0), [ClipName(name: "cork", origin: .typed)])

        let retrimmed = ClipEditorResult(
            window: TrickWindow(startTime: 1.2, endTime: 2), cropRect: clip.cropRect, followCrop: clip.followCrop)
        model.applyEditorResult(retrimmed, to: clip.id)
        XCTAssertFalse(model.clipsToName[0].isAutoDetected)
        XCTAssertEqual(names(model, 0), [ClipName(name: "cork", origin: .typed)])
    }

    // MARK: - Contribution plan

    private static func posed(from start: TimeInterval, to end: TimeInterval) -> [PoseFrameResult] {
        stride(from: start, through: end, by: 0.1).enumerated().map { index, time in
            PoseFrameResult(
                frameIndex: index, timestamp: time,
                keypoints: PoseKeypoint.names.map { PoseKeypoint(name: $0, y: 0.5, x: 0.5, confidence: 0.9) })
        }
    }

    /// With Contribute named clips on, only saved, named clips go; the sequence is the person's
    /// of the first clip marked as the user, and another person's clip stays behind.
    func testPlanSendsTheFirstPersonsSavedNamedClips() async {
        let named = [ClipName(name: "cork", origin: .typed)]
        let first = item(1, person: 1, names: named)
        let second = item(4, person: 2, names: named)
        let unnamed = item(6, person: 1)
        let model = viewModel([first, second, unnamed], poseFrames: Self.posed(from: 0, to: 10), contributes: true)
        _ = await model.save()

        let plan = model.contributionPlan()
        XCTAssertEqual(plan.clips.map(\.item.id), [first.id, second.id])
        XCTAssertEqual(plan.clips.map(\.status), [.ready, .otherPerson])
        XCTAssertEqual(plan.source?.clips.map(\.clipID), [first.id])
        XCTAssertEqual(plan.source?.videoID, VideoIdentity.videoID(forAssetIdentifier: "asset-1"))
    }

    /// Contribute named clips off, or a video with no pose analysis ("Clip it"): nothing to
    /// contribute, so the sheet never opens.
    func testPlanIsEmptyWhileTheSettingIsOffOrTheVideoHasNoPose() async {
        let named = [ClipName(name: "cork", origin: .typed)]
        let off = viewModel([item(1, names: named)], poseFrames: Self.posed(from: 0, to: 10))
        _ = await off.save()
        XCTAssertFalse(off.contributionPlan().hasClips)

        let unposed = viewModel([item(1, names: named)], contributes: true)
        _ = await unposed.save()
        XCTAssertFalse(unposed.contributionPlan().hasClips)
    }

    func testPlanRefusesAVideoPoseTrackingMostlyLost() async {
        let clip = item(1, names: [ClipName(name: "cork", origin: .typed)])
        // Pose only at the very start and end: the window from 1 s to 2 s is all gaps.
        let model = viewModel(
            [clip], poseFrames: Self.posed(from: 0, to: 0.3) + Self.posed(from: 9, to: 10), contributes: true)
        _ = await model.save()

        let plan = model.contributionPlan()
        XCTAssertEqual(plan.quality, .unusable)
        XCTAssertNil(plan.source)
    }

    // MARK: - Save Clips

    private static let cork = [ClipName(name: "cork", origin: .typed)]

    /// A farm this build can reach, with an account that hasn't agreed to contribute; `nil` for a
    /// build with no farm.
    private func makeAccount(farm: ScriptedFarm?) -> FarmAccount {
        FarmAccount(client: farm?.client, credentials: FarmCredentials(store: MemorySecrets()))
    }

    /// An outbox over its own directory and settings, with Contribute named clips set to
    /// `contributes`: off, it clears whatever is queued.
    private func makeOutbox(_ account: FarmAccount, contributes: Bool = false) -> ContributionOutbox {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("turnip-name-clips-outbox-\(UUID().uuidString)", isDirectory: true)
        let settings = TurnipSettingsStore(defaults: UserDefaults(suiteName: "NameClipsTests-\(UUID().uuidString)")!)
        settings.contributesClips = contributes
        return ContributionOutbox(
            account: account, settings: settings, store: ContributionOutboxStore(directory: directory),
            savedClip: { _ in nil }, vocabulary: { .seed })
    }

    private func saveOutcome(of model: ClipListViewModel, farm: ScriptedFarm?) async -> String {
        let account = makeAccount(farm: farm)
        switch await model.saveClips(account: account, outbox: makeOutbox(account)) {
        case .failed: return "failed"
        case .finished: return "finished"
        case .asksToContribute: return "asks"
        case .invitesToContribute: return "invites"
        }
    }

    /// Clip List's and Name Clips' Save Clips: a clip that fails keeps the screen up, whatever the
    /// farm would have asked.
    func testSaveClipsStaysUpWhenAClipFails() async {
        let model = viewModel(
            [item(1, names: Self.cork)], poseFrames: Self.posed(from: 0, to: 10), contributes: true, exportFails: true)
        let outcome = await saveOutcome(of: model, farm: ScriptedFarm([]))
        XCTAssertEqual(outcome, "failed")
    }

    /// A saved, named clip of the user on an analyzed video asks an account that hasn't agreed,
    /// before Home.
    func testSaveClipsAsksBeforeHomeUntilTheAccountHasAgreed() async {
        let model = viewModel([item(1, names: Self.cork)], poseFrames: Self.posed(from: 0, to: 10), contributes: true)
        let outcome = await saveOutcome(of: model, farm: ScriptedFarm([]))
        XCTAssertEqual(outcome, "asks")
    }

    /// Once the account has agreed, the save asks nothing: its named clips go to the outbox and the
    /// screen goes straight to Home. No one is signed in, so nothing is sent from here.
    func testSaveClipsQueuesTheClipsOnceTheAccountHasAgreed() async {
        let model = viewModel([item(1, names: Self.cork)], poseFrames: Self.posed(from: 0, to: 10), contributes: true)
        let credentials = FarmCredentials(store: MemorySecrets())
        credentials.signedIn(sessionToken: "tok", appleUserID: "user-1")
        credentials.agreeAndRecordOnFarm()
        credentials.signedOut()
        let account = FarmAccount(client: ScriptedFarm([]).client, credentials: credentials)
        let outbox = makeOutbox(account, contributes: true)

        let outcome = await model.saveClips(account: account, outbox: outbox)
        guard case .finished = outcome else { return XCTFail("an account that agreed was asked again") }
        XCTAssertEqual(outbox.waitingClipCount, 1, "the agreed save's clip never reached the outbox")
        await outbox.cancelAll()
    }

    /// With nothing to send — Contribute named clips off and contributing already offered, or no
    /// farm in this build — the save goes straight to Home.
    func testSaveClipsGoesHomeWithNothingToSend() async {
        let off = viewModel([item(1, names: Self.cork)], poseFrames: Self.posed(from: 0, to: 10))
        let offOutcome = await saveOutcome(of: off, farm: ScriptedFarm([]))
        XCTAssertEqual(offOutcome, "finished")

        let noFarm = viewModel([item(1, names: Self.cork)], poseFrames: Self.posed(from: 0, to: 10), contributes: true)
        let noFarmOutcome = await saveOutcome(of: noFarm, farm: nil)
        XCTAssertEqual(noFarmOutcome, "finished")
    }

    // MARK: - Offering contributing

    private static func settingsSuite() -> TurnipSettingsStore {
        TurnipSettingsStore(defaults: UserDefaults(suiteName: "NameClipsTests-\(UUID().uuidString)")!)
    }

    /// The offer over `settings`, on a storefront where contributing is offered.
    private static func offer(over settings: TurnipSettingsStore) -> OfferContributing {
        { await ContributionInvitation.offerOnce(settings: settings, availability: { .available }) }
    }

    /// The whole flow with Contribute named clips off: a clip of the user, named, on an analyzed
    /// video, saved. That save offers contributing with the clips it would send, before Home; the
    /// next save goes straight to Home.
    func testSaveClipsOffersContributingOnceWithTheSwitchOff() async {
        let settings = Self.settingsSuite()
        let clip = item(1, person: 1, names: Self.cork)
        let first = viewModel(
            [clip], poseFrames: Self.posed(from: 0, to: 10), offerContributing: Self.offer(over: settings))
        let account = makeAccount(farm: ScriptedFarm([]))

        let outcome = await first.saveClips(account: account, outbox: makeOutbox(account))

        guard case .invitesToContribute(let plan) = outcome else {
            return XCTFail("the save didn't offer contributing")
        }
        XCTAssertEqual(plan.source?.clips.map(\.clipID), [clip.id])
        XCTAssertTrue(settings.hasBeenOfferedContributing)
        let second = viewModel(
            [item(1, names: Self.cork)], poseFrames: Self.posed(from: 0, to: 10),
            offerContributing: Self.offer(over: settings))
        let secondOutcome = await saveOutcome(of: second, farm: ScriptedFarm([]))
        XCTAssertEqual(secondOutcome, "finished")
    }

    /// A save whose clips couldn't be sent goes straight to Home and keeps the offer for one that
    /// could: a clip with no name, a video with no pose analysis ("Clip it"), one whose pose
    /// tracking was mostly lost, a clip of someone else, a build with no farm.
    func testSaveClipsKeepsTheOfferForClipsThatCouldBeSent() async {
        let settings = Self.settingsSuite()
        let offer = Self.offer(over: settings)
        let posed = Self.posed(from: 0, to: 10)
        let someoneElse = viewModel([item(1, names: Self.cork)], poseFrames: posed, offerContributing: offer)
        someoneElse.setIsMe(false, for: someoneElse.clipsToName[0].id)
        let saves: [(String, ClipListViewModel)] = [
            ("no name", viewModel([item(1)], poseFrames: posed, offerContributing: offer)),
            ("no pose", viewModel([item(1, names: Self.cork)], offerContributing: offer)),
            // Pose only at the very start and end: the clip from 1 s to 2 s is all gaps.
            ("pose mostly lost", viewModel(
                [item(1, names: Self.cork)], poseFrames: Self.posed(from: 0, to: 0.3) + Self.posed(from: 9, to: 10),
                offerContributing: offer)),
            ("someone else", someoneElse)
        ]
        let noFarm = viewModel([item(1, names: Self.cork)], poseFrames: posed, offerContributing: offer)

        for (label, model) in saves {
            let outcome = await saveOutcome(of: model, farm: ScriptedFarm([]))
            XCTAssertEqual(outcome, "finished", label)
        }
        let noFarmOutcome = await saveOutcome(of: noFarm, farm: nil)
        XCTAssertEqual(noFarmOutcome, "finished", "no farm")
        XCTAssertFalse(settings.hasBeenOfferedContributing)
    }

    /// The screen stays saving until the outcome is known: the offer is read after the clips are in
    /// Photos, and a tap or Back landing while it is would otherwise find the screen free.
    func testSaveClipsStaysSavingWhileTheOfferIsRead() async {
        var model: ClipListViewModel?
        var savingWhileOffered = false
        model = viewModel(
            [item(1, names: Self.cork)], poseFrames: Self.posed(from: 0, to: 10),
            offerContributing: {
                savingWhileOffered = model?.isSaving ?? false
                return false
            })
        guard let saving = model else { return XCTFail("no view model") }

        let outcome = await saveOutcome(of: saving, farm: ScriptedFarm([]))

        XCTAssertEqual(outcome, "finished")
        XCTAssertTrue(savingWhileOffered, "the screen was free while the offer was read")
        XCTAssertFalse(saving.isSaving)
    }

    /// An account that has agreed, and then turned the switch off, isn't offered it again.
    func testSaveClipsDoesNotOfferContributingToAnAccountThatAgreed() async {
        let settings = Self.settingsSuite()
        let model = viewModel(
            [item(1, names: Self.cork)], poseFrames: Self.posed(from: 0, to: 10),
            offerContributing: Self.offer(over: settings))
        let credentials = FarmCredentials(store: MemorySecrets())
        credentials.signedIn(sessionToken: "tok", appleUserID: "user-1")
        credentials.agreeAndRecordOnFarm()
        let account = FarmAccount(client: ScriptedFarm([]).client, credentials: credentials)

        let outcome = await model.saveClips(account: account, outbox: makeOutbox(account))

        guard case .finished = outcome else { return XCTFail("an account that agreed was offered contributing") }
        XCTAssertFalse(settings.hasBeenOfferedContributing)
    }

    // MARK: - Card size

    /// The card's side depends on the screen alone: the width less its insets, giving up height
    /// only where the naming controls wouldn't fit below it, and never below a usable floor.
    func testCardSideIsTheWidthUnlessTheControlsWouldNotFit() {
        XCTAssertEqual(NameClipsLayout.cardSide(for: CGSize(width: 440, height: 700)), 408)
        XCTAssertEqual(NameClipsLayout.cardSide(for: CGSize(width: 393, height: 585)), 345)
        XCTAssertEqual(NameClipsLayout.cardSide(for: CGSize(width: 375, height: 473)), 233)
        XCTAssertEqual(NameClipsLayout.cardSide(for: CGSize(width: 320, height: 400)), 220)
    }

    /// The card follows the page until it settles, bottom bar and all, but not the bar stepping
    /// aside for the keyboard while typing, nor the bar coming back above a keyboard that is
    /// still leaving (Needs a name). Sizes measured on an iPhone SE.
    func testCardFollowsThePageUnlessTyping() {
        let barless = CGSize(width: 375, height: 576.5)
        let settled = CGSize(width: 375, height: 502.5)
        let typing = CGSize(width: 375, height: 593)
        XCTAssertTrue(NameClipsLayout.acceptsMeasurement(barless, over: .zero, isTyping: false))
        XCTAssertTrue(NameClipsLayout.acceptsMeasurement(settled, over: barless, isTyping: false))
        XCTAssertFalse(NameClipsLayout.acceptsMeasurement(typing, over: settled, isTyping: true))
        XCTAssertFalse(NameClipsLayout.acceptsMeasurement(
            CGSize(width: 375, height: 242.5), over: settled, isTyping: true))
        XCTAssertTrue(NameClipsLayout.acceptsMeasurement(typing, over: .zero, isTyping: true))
        XCTAssertTrue(NameClipsLayout.acceptsMeasurement(
            CGSize(width: 667, height: 300), over: settled, isTyping: true))
    }

    // MARK: - Vocabulary

    func testVocabularyResolvesSpellingsAndSuggestsCorrections() {
        let vocabulary = TrickVocabulary.seed
        XCTAssertEqual(vocabulary.canonicalName(for: " CorkScrew "), "cork")
        XCTAssertNil(vocabulary.canonicalName(for: "butterfly twist"))
        XCTAssertEqual(vocabulary.names(matching: "co"), ["cork", "scoot"])
        XCTAssertEqual(vocabulary.names(matching: ""), ["cartfull", "cork", "gainer", "hook", "scoot"])
        XCTAssertEqual(vocabulary.suggestedCorrection(for: "gainr"), "gainer")
        XCTAssertEqual(vocabulary.suggestedCorrection(for: "corkscrew"), "cork")
        XCTAssertNil(vocabulary.suggestedCorrection(for: "cork"))
        XCTAssertNil(vocabulary.suggestedCorrection(for: "bok"), "two edits from hook is too far for three letters")
    }

    /// The newest vocabulary wins, and a fetched one survives a relaunch.
    func testVocabularyStoreAdoptsOnlyANewerFetchAndCachesIt() async throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("vocab-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: cache) }
        let newer = #"{"taxonomy_version":4,"vocabulary":[{"canonical":"btwist","aliases":["butterfly twist"]}]}"#
        let client = FarmClient(baseURL: URL(string: "https://farm.test")!) { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(newer.utf8), response)
        }
        let store = VocabularyStore(client: client, cacheURL: cache)
        XCTAssertEqual(store.current, .seed)
        await store.refreshIfStale()
        XCTAssertEqual(store.current.taxonomyVersion, 4)
        XCTAssertEqual(VocabularyStore(client: nil, cacheURL: cache).current.taxonomyVersion, 4)
    }
}
