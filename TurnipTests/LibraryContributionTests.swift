import XCTest
@testable import Turnip

@MainActor
final class LibraryContributionTests: XCTestCase {
    private var directory: URL!
    private var outboxDirectory: URL!
    private var libraryURL: URL { directory.appendingPathComponent("library.json") }
    private var outboxes: [ContributionOutbox] = []

    override func setUp() {
        super.setUp()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("turnip-lib-contrib-\(UUID().uuidString)", isDirectory: true)
        directory = base.appendingPathComponent("library", isDirectory: true)
        outboxDirectory = base.appendingPathComponent("outbox", isDirectory: true)
    }

    override func tearDown() async throws {
        for outbox in outboxes { await outbox.cancelAll() }
        outboxes = []
        try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
        try await super.tearDown()
    }

    private func healthyPose(frameCount: Int = 40) -> ContributionPose {
        ContributionPose(
            sampleRate: 10,
            slots: Array(repeating: Array(repeating: 0.5, count: 51), count: frameCount))
    }

    private func patchyPose() -> ContributionPose {
        // Frames 0..<20 healthy (0–2s), frames 20..<40 all gaps (2–4s).
        let good = Array(repeating: Float(0.5), count: 51)
        let slots: [[Float]?] = Array(repeating: good, count: 20) + Array(repeating: nil, count: 20)
        return ContributionPose(sampleRate: 10, slots: slots)
    }

    private func makeLibrary(vocabulary: @escaping @MainActor () -> TrickVocabulary = { .seed }) -> ClipLibrary {
        ClipLibrary(fileURL: libraryURL, vocabulary: vocabulary)
    }

    private func makeClip(
        id: UUID = UUID(),
        sourceAssetID: String = "asset-1",
        startTime: TimeInterval = 0.5,
        endTime: TimeInterval = 1.5,
        names: [String] = ["cork"],
        isMe: Bool = true,
        poseID: String? = "pose-1",
        contributedNames: [ClipName]? = nil
    ) -> LibraryClip {
        LibraryClip(
            id: id,
            sourceAssetID: sourceAssetID,
            startTime: startTime,
            endTime: endTime,
            exportAssetID: "export-\(id.uuidString)",
            names: names.map { ClipName(name: $0, origin: .typed) },
            isMe: isMe,
            isAutoDetected: true,
            poseID: poseID,
            recordedAt: .distantPast,
            savedAt: .distantPast,
            contributedNames: contributedNames)
    }

    private func makeAccount(
        client: FarmClient,
        signedIn: Bool = true,
        consented: Bool = true
    ) -> FarmAccount {
        let credentials = FarmCredentials(store: MemorySecrets())
        if consented {
            credentials.signedIn(sessionToken: "tok", appleUserID: "user-1")
            credentials.agreeAndRecordOnFarm()
            if !signedIn { credentials.signedOut() }
        } else if signedIn {
            credentials.signedIn(sessionToken: "tok", appleUserID: "user-1")
        }
        return FarmAccount(client: client, credentials: credentials)
    }

    private func makeSettings(contributes: Bool = true) -> TurnipSettingsStore {
        let suite = "LibraryContributionTests-\(UUID().uuidString)"
        let store = TurnipSettingsStore(defaults: UserDefaults(suiteName: suite)!)
        store.contributesClips = contributes
        return store
    }

    private func makeOutbox(
        account: FarmAccount,
        settings: TurnipSettingsStore,
        library: ClipLibrary,
        vocabulary: @escaping @MainActor () -> TrickVocabulary = { .seed }
    ) -> ContributionOutbox {
        let outbox = ContributionOutbox(
            account: account,
            settings: settings,
            store: ContributionOutboxStore(directory: outboxDirectory),
            savedClip: { library.clip($0) },
            vocabulary: vocabulary,
            onDelivered: { library.markContributed($0) })
        outboxes.append(outbox)
        return outbox
    }

    private func settled(_ outbox: ContributionOutbox, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<2500 {
            if outbox.drain == nil { return }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTFail("outbox never settled", file: file, line: line)
    }

    private func registered(_ videoID: String) -> ScriptedFarm.Reply {
        .init(status: 200, body: """
            {"source_id":"\(videoID)","r2_key":"poses/x.tkp1.gz","upload_url":"https://r2.test/put",\
            "upload_expires_at":"2026-10-06T08:00:00Z","blob_present":true}
            """)
    }

    private func readBack(clipID: UUID, names: [String]) -> ScriptedFarm.Reply {
        let labels = names.map { #"{"name":"\#($0)","origin":"typed"}"# }.joined(separator: ",")
        return .init(status: 200, body: """
            {"source":{"id":"x","frame_count":40,"sha256":"d"},"clips":[\
            {"id":"\(clipID.uuidString.lowercased())","start_frame":5,"end_frame":15,"labels":[\(labels)]}]}
            """)
    }

    // MARK: - Codable backwards compatibility & markContributed

    /// A `LibraryClip` JSON saved before `contributedNames` existed decodes cleanly with `nil`.
    func testLibraryClipDecodesWithoutContributedNamesKey() throws {
        let legacyJSON = Data("""
            {
              "id": "8F0E2C4A-1B2D-4E5F-9A0B-1C2D3E4F5A6B",
              "sourceAssetID": "asset-legacy",
              "startTime": 1.0,
              "endTime": 2.5,
              "exportAssetID": "export-legacy",
              "names": [{"name": "cork", "origin": "typed"}],
              "isMe": true,
              "isAutoDetected": true,
              "poseID": "pose-legacy",
              "recordedAt": 0,
              "savedAt": 0
            }
            """.utf8)
        let decoded = try JSONDecoder().decode(LibraryClip.self, from: legacyJSON)
        XCTAssertNil(decoded.contributedNames)
        XCTAssertEqual(decoded.poseID, "pose-legacy")
    }

    func testMarkContributedPersistsAcrossRelaunch() {
        let library = makeLibrary()
        let clipID = UUID()
        library.record(
            LibrarySave(sourceAssetID: "asset-1", sourceDuration: 10, clips: [
                LibrarySave.Clip(
                    id: clipID, window: TrickWindow(startTime: 1, endTime: 2), exportAssetID: "exp-1",
                    names: [ClipName(name: "cork", origin: .typed)], isMe: true, isAutoDetected: true,
                    proposal: nil, poseID: "pose-1")
            ]),
            sourceRecordedAt: nil)
        let delivered = [ClipContribution(
            clipID: clipID, window: TrickWindow(startTime: 1, endTime: 2),
            autoDetected: true, names: [ClipName(name: "cork", origin: .typed)])]
        library.markContributed(delivered)

        let relaunched = makeLibrary()
        XCTAssertEqual(relaunched.clip(clipID)?.contributedNames, [ClipName(name: "cork", origin: .typed)])
    }

    // MARK: - LibraryContribution selection rules

    func testFiltersOutSomeoneElseUnnamedMissingPoseAndGapHeavyWindows() {
        let pose = patchyPose()
        let good = makeClip(startTime: 0.2, endTime: 1.5, names: ["cork"], poseID: "p1")
        let gapHeavy = makeClip(startTime: 2.1, endTime: 3.8, names: ["gainer"], poseID: "p1")
        let someoneElse = makeClip(startTime: 0.2, endTime: 1.5, names: ["cork"], isMe: false, poseID: "p1")
        let unnamed = makeClip(startTime: 0.2, endTime: 1.5, names: [], poseID: "p1")
        let noPose = makeClip(startTime: 0.2, endTime: 1.5, names: ["cork"], poseID: nil)
        let missingBlob = makeClip(
            sourceAssetID: "asset-2", startTime: 0.2, endTime: 1.5, names: ["cork"], poseID: "gone")

        let all = [good, gapHeavy, someoneElse, unnamed, noPose, missingBlob]
        let sources = LibraryContribution.sources(
            for: all,
            in: all,
            pose: { $0 == "p1" ? pose : nil },
            vocabulary: .seed,
            requireKnownVocabularyName: true)

        XCTAssertEqual(sources.count, 1)
        XCTAssertEqual(sources[0].clips.map(\.clipID), [good.id])
    }

    /// One pose track owns a source on the farm: if a clip on pose track B was already contributed,
    /// clips on pose track A of the same video are skipped rather than overwriting track B's pose.
    func testSinglePoseTrackPrefersAlreadyContributedTrack() {
        let trackA = makeClip(names: ["cork"], poseID: "pose-a")
        let trackBContributed = makeClip(
            names: ["gainer"], poseID: "pose-b", contributedNames: [ClipName(name: "gainer", origin: .typed)])
        let trackBNew = makeClip(names: ["hook"], poseID: "pose-b")
        let all = [trackA, trackBContributed, trackBNew]

        let eligible = LibraryContribution.eligibleBackfillClips(in: all, vocabulary: .seed)
        XCTAssertEqual(eligible.map(\.id), [trackBNew.id])
    }

    func testBackfillSkipsUnknownOnlyNamesWhileProfileEditIncludesThemForCandidateSuggestion() {
        let pose = healthyPose()
        let clip = makeClip(names: ["backflip"], poseID: "p1")

        let backfill = LibraryContribution.sources(
            for: [clip], in: [clip], pose: { _ in pose },
            vocabulary: .seed, requireKnownVocabularyName: true)
        XCTAssertTrue(backfill.isEmpty)

        let edited = LibraryContribution.sources(
            for: [clip], in: [clip], pose: { _ in pose },
            vocabulary: .seed, requireKnownVocabularyName: false)
        XCTAssertEqual(edited.count, 1)
        XCTAssertEqual(edited[0].clips.map(\.clipID), [clip.id])
    }

    // MARK: - Outbox integration

    /// Naming a saved clip after saving enqueues it using its `SourcePoseStore` blob, uploads known
    /// names, suggests unknown names, records only the delivered vocabulary names, and later
    /// backfills once the unknown name is promoted into the vocabulary.
    func testPostSaveNamingAndPostPromotionBackfillEndToEnd() async throws {
        let library = makeLibrary()
        let poseID = try XCTUnwrap(library.poseStore.store(healthyPose()))
        let clipID = UUID()
        library.record(
            LibrarySave(sourceAssetID: "asset-post-save", sourceDuration: 4, clips: [
                LibrarySave.Clip(
                    id: clipID, window: TrickWindow(startTime: 0.5, endTime: 1.5), exportAssetID: "exp-1",
                    names: [], isMe: true, isAutoDetected: true, proposal: nil, poseID: poseID)
            ]),
            sourceRecordedAt: nil)

        // User names the clip in Profile with one known name ("cork") and one unpromoted name ("backflip").
        library.addName("cork", origin: .vocabulary, to: clipID)
        library.addName("backflip", origin: .typed, to: clipID)

        let videoID = VideoIdentity.videoID(forAssetIdentifier: "asset-post-save")
        let farm = ScriptedFarm([
            .init(status: 202, body: ""), // POST /api/labels/candidates for "backflip"
            registered(videoID), .init(status: 200, body: #"{"clips":[]}"#),
            readBack(clipID: clipID, names: ["cork"])
        ])
        var currentVocab = TrickVocabulary.seed
        let outbox = makeOutbox(
            account: makeAccount(client: farm.client), settings: makeSettings(contributes: true),
            library: library, vocabulary: { currentVocab })

        await outbox.enqueueEditedClips([clipID], from: library)
        await settled(outbox)

        XCTAssertEqual(farm.calls, [
            "POST /api/labels/candidates", "POST /api/sources", "POST /api/clips", "GET /api/sources/\(videoID)"
        ])
        // Only the delivered vocabulary name is recorded in `contributedNames`.
        XCTAssertEqual(library.clip(clipID)?.contributedNames?.map(\.name), ["cork"])
        // Under v1 seed, nothing else needs backfill.
        XCTAssertEqual(LibraryContribution.eligibleBackfillClips(in: library.clips, vocabulary: currentVocab).count, 0)

        // Now the maintainer promotes "backflip" into taxonomy v2.
        currentVocab = TrickVocabulary(
            taxonomyVersion: 2,
            entries: TrickVocabulary.seed.entries + [
                TrickVocabulary.Entry(canonical: "backflip", aliases: ["backflip"])
            ])
        XCTAssertEqual(LibraryContribution.eligibleBackfillClips(in: library.clips, vocabulary: currentVocab).count, 1)

        farm.script([
            registered(videoID),
            .init(status: 200, body: #"{"clips":[]}"#),
            readBack(clipID: clipID, names: ["cork", "backflip"])
        ])
        let queuedCount = await outbox.enqueueSavedClips(from: library)
        XCTAssertEqual(queuedCount, 1)
        await settled(outbox)

        XCTAssertEqual(library.clip(clipID)?.contributedNames?.map(\.name), ["cork", "backflip"])
        XCTAssertEqual(LibraryContribution.eligibleBackfillClips(in: library.clips, vocabulary: currentVocab).count, 0)
    }

    /// Respects consent, sign-in, and the Contribute named clips toggle: nothing queues when any
    /// of the three is off.
    func testDoesNotEnqueueWithoutConsentSignInOrSwitch() async throws {
        let library = makeLibrary()
        let poseID = try XCTUnwrap(library.poseStore.store(healthyPose()))
        let clipID = UUID()
        library.record(
            LibrarySave(sourceAssetID: "asset-gated", sourceDuration: 4, clips: [
                LibrarySave.Clip(
                    id: clipID, window: TrickWindow(startTime: 0.5, endTime: 1.5), exportAssetID: "exp-1",
                    names: [ClipName(name: "cork", origin: .typed)], isMe: true, isAutoDetected: true,
                    proposal: nil, poseID: poseID)
            ]),
            sourceRecordedAt: nil)

        struct GateCase {
            let contributes: Bool
            let signedIn: Bool
            let consented: Bool
        }
        let farm = ScriptedFarm([])
        let cases = [
            GateCase(contributes: false, signedIn: true, consented: true),
            GateCase(contributes: true, signedIn: false, consented: true),
            GateCase(contributes: true, signedIn: true, consented: false)
        ]
        for gate in cases {
            let outbox = makeOutbox(
                account: makeAccount(client: farm.client, signedIn: gate.signedIn, consented: gate.consented),
                settings: makeSettings(contributes: gate.contributes),
                library: library)
            await outbox.enqueueEditedClips([clipID], from: library)
            let backfillCount = await outbox.enqueueSavedClips(from: library)
            XCTAssertEqual(backfillCount, 0)
            XCTAssertTrue(outbox.jobs.isEmpty)
        }
        XCTAssertEqual(farm.calls, [])
    }
}
