import Foundation

/// The one save that offers contributing to someone who hasn't found Settings' Contribute named
/// clips switch (`docs/CONTRIBUTION_DESIGN.md` §3.3): the contribution sheet opens on "Help improve
/// Turnip?" before its agreement. Offered once per install, and only where contributing is offered
/// at all (`ContributionRegion`). A user who changed the switch in Settings has already been offered
/// it (`TurnipSettingsStore.hasBeenOfferedContributing`).
enum ContributionInvitation {
    /// Whether this save offers contributing, recording the offer when it does: true once, and
    /// never where contributing isn't offered. The save decides first whether its clips could be
    /// contributed at all (`ClipListViewModel.saveClips`), so a save with nothing to send doesn't
    /// use the offer up.
    @MainActor
    static func offerOnce(
        settings: TurnipSettingsStore = .shared,
        availability: () async -> ContributionRegion.Availability = ContributionRegion.currentAvailability
    ) async -> Bool {
        guard !settings.hasBeenOfferedContributing, await availability() == .available else { return false }
        return settings.recordContributingOffered()
    }
}
