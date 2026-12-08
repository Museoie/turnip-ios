import SwiftUI

/// The contribution confirmation sheet (`docs/CONTRIBUTION_DESIGN.md` §3.3), shown until the
/// account has agreed: the saved, named clips Settings' Contribute named clips offers, with their
/// names; what is sent and what never is; the disclosure the farm requires; the 16-or-older
/// confirmation; sign-in when there is no session; and Confirm, which covers these clips and every
/// later save. Cancel sends nothing and agrees to nothing — the clips are already saved.
///
/// When it `invites`, the one save that offers contributing with Contribute named clips off
/// (`ContributionInvitation`), it first asks "Help improve Turnip?". Continue goes on to the
/// agreement, whose Confirm also turns the switch on (`ContributionOutbox.confirm`); Not Now there
/// leaves the switch off, and no save asks again.
struct ContributionSheet: View {
    let plan: ContributionPlan
    @ObservedObject var account: FarmAccount
    let invites: Bool
    let thumbnail: (ClipListItem) async -> CGImage?
    let confirm: (SourceContribution) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var signInFailure: String?
    @State private var confirmsAge = false
    /// Whether Continue has taken the invitation on to the agreement.
    @State private var hasContinued = false

    private var isInviting: Bool { invites && !hasContinued }

    var body: some View {
        NavigationStack {
            Group {
                if isInviting { invitation } else { agreement }
            }
            .navigationTitle(isInviting ? Text(verbatim: "") : Text("Contribute Clips"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Not Now") { dismiss() }
                        .accessibilityIdentifier("contribution-dismiss")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if isInviting {
                    PrimaryActionBar("Continue") { hasContinued = true }
                        .accessibilityIdentifier("contribution-continue")
                } else {
                    PrimaryActionBar(
                        "Agree and Contribute",
                        isEnabled: Self.canConfirm(isSignedIn: account.isSignedIn, plan: plan, confirmsAge: confirmsAge)
                    ) {
                        guard confirmsAge, let source = plan.source else { return }
                        confirm(source)
                        dismiss()
                    }
                    .accessibilityIdentifier("contribution-confirm")
                }
            }
            .errorAlert("Couldn't sign in", message: $signInFailure)
        }
    }

    /// The offer, before anything is agreed: what contributing is for, what it would send, and
    /// that the choice stays in Settings.
    private var invitation: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .font(.system(size: 44))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Help improve Turnip?")
                    .font(.title2.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("contribution-invitation")
                Text("""
                    Your named clips can help improve Turnip's trick detection. Only pose keypoints, \
                    each clip's start and end, and its trick names would be sent. Your video never \
                    leaves this iPhone.
                    """)
                Text("""
                    Next, you'll see what's sent and can agree to it. Nothing is sent unless you do, \
                    and you can turn Contribute named clips on or off in Settings at any time.
                    """)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
    }

    private var agreement: some View {
        List {
            Section {
                ForEach(plan.clips, id: \.item.id) { entry in
                    ContributionClipRow(item: entry.item, status: entry.status, thumbnail: thumbnail)
                }
            } footer: {
                qualityNote
            }
            Section("What's sent") {
                Text(ContributionDisclosure.payload)
                Text(ContributionDisclosure.newNames)
                    .accessibilityIdentifier("contribution-new-names")
                Text(ContributionDisclosure.ongoing)
                    .accessibilityIdentifier("contribution-ongoing")
                Text(ContributionDisclosure.linkWindow)
                Text(ContributionDisclosure.deletionReach)
                Label {
                    Text(ContributionDisclosure.consent)
                } icon: {
                    Image(systemName: "person").foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("contribution-consent")
            }
            .font(.footnote)
            Section {
                Toggle(ContributionDisclosure.ageConfirmation, isOn: $confirmsAge)
                    .accessibilityIdentifier("contribution-age")
            } footer: {
                Text(ContributionDisclosure.ageRequirement)
            }
            if !account.isSignedIn {
                Section {
                    FarmSignInButton(account: account, failureMessage: $signInFailure)
                        .accessibilityIdentifier("contribution-sign-in")
                } footer: {
                    Text("Contributing needs a Turnip account. Nothing else in the app does.")
                }
            }
        }
    }

    /// Confirm needs a session, something to send, and the 16-or-older confirmation: the farm takes
    /// contributions only from people who are 16 or older (`docs/CONTRIBUTION_DESIGN.md` §3.3).
    static func canConfirm(isSignedIn: Bool, plan: ContributionPlan, confirmsAge: Bool) -> Bool {
        isSignedIn && plan.source != nil && confirmsAge
    }

    @ViewBuilder
    private var qualityNote: some View {
        switch plan.quality {
        case .good: EmptyView()
        case .patchy:
            Text("Pose tracking lost the athlete in parts of these clips. They can still help.")
        case .unusable where !plan.hasReadyClips:
            Text("Only clips marked as you are contributed, and none of these is.")
        case .unusable:
            Text("""
                Pose tracking couldn't follow this video well enough to contribute it. \
                A slo-mo re-record usually helps.
                """)
        }
    }
}

private struct ContributionClipRow: View {
    let item: ClipListItem
    let status: ContributionPlan.ClipStatus
    let thumbnail: (ClipListItem) async -> CGImage?
    @State private var image: CGImage?

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let image {
                    Image(decorative: image, scale: 1, orientation: .up).resizable().scaledToFill()
                } else {
                    Color(.quaternarySystemFill)
                }
            }
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text(item.names.map(\.name).joined(separator: " · "))
                    .font(.body.weight(.semibold))
                Text(item.durationLabel).font(.caption).foregroundStyle(.secondary)
                switch status {
                case .ready:
                    EmptyView()
                case .someoneElse:
                    Label("Someone else. Stays on this iPhone.", systemImage: "person.2")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .otherPerson:
                    Text("Another person in this video. Their clips can't be contributed yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .opacity(status == .ready ? 1 : 0.5)
        .task { image = await thumbnail(item) }
    }
}
