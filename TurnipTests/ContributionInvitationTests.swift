import XCTest
@testable import Turnip

/// `ContributionInvitation.offerOnce` (`docs/CONTRIBUTION_DESIGN.md` §3.3): contributing is offered
/// once, only where it is offered at all, and never to someone who has already moved the switch.
/// Each test runs over its own `UserDefaults` suite.
@MainActor
final class ContributionInvitationTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "com.hoiekim.turnip.tests.invitation.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        try await super.tearDown()
    }

    private func offer(
        _ settings: TurnipSettingsStore, availability: ContributionRegion.Availability = .available
    ) async -> Bool {
        await ContributionInvitation.offerOnce(settings: settings, availability: { availability })
    }

    func testContributingIsOfferedOnce() async {
        let settings = TurnipSettingsStore(defaults: defaults)

        let first = await offer(settings)
        let second = await offer(settings)

        XCTAssertTrue(first)
        XCTAssertFalse(second)
        XCTAssertTrue(settings.hasBeenOfferedContributing)
    }

    /// The offer survives a relaunch: a new store over the same suite doesn't offer it again.
    func testTheOfferIsRememberedAcrossLaunches() async {
        let first = await offer(TurnipSettingsStore(defaults: defaults))
        let relaunched = await offer(TurnipSettingsStore(defaults: defaults))

        XCTAssertTrue(first)
        XCTAssertFalse(relaunched)
    }

    /// Where contributing isn't offered, nothing is, and the offer is kept for a storefront where
    /// it is.
    func testNothingIsOfferedWhereContributingIsNot() async {
        let settings = TurnipSettingsStore(defaults: defaults)

        let unavailableHere = await offer(settings, availability: .unavailableHere)
        let needsAppStoreAccount = await offer(settings, availability: .needsAppStoreAccount)

        XCTAssertFalse(unavailableHere)
        XCTAssertFalse(needsAppStoreAccount)
        XCTAssertFalse(settings.hasBeenOfferedContributing)
        let available = await offer(settings)
        XCTAssertTrue(available)
    }

    /// Someone who turned Contribute named clips on in Settings has found it, even after turning it
    /// off again, so no save offers it.
    func testMovingTheSwitchCountsAsTheOffer() async {
        let settings = TurnipSettingsStore(defaults: defaults)
        settings.contributesClips = true
        settings.contributesClips = false

        let offered = await offer(settings)

        XCTAssertFalse(offered)
    }

    /// Setting the switch to what it already is, as Settings does to an off switch where
    /// contributing isn't offered, isn't a change, so the offer stays.
    func testSettingTheSwitchToItsOwnValueKeepsTheOffer() async {
        let settings = TurnipSettingsStore(defaults: defaults)
        settings.contributesClips = false

        let offered = await offer(settings)

        XCTAssertTrue(offered)
    }
}
