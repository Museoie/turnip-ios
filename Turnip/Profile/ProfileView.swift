import SwiftUI

/// A screen pushed from the Profile page (`docs/PROFILE_DESIGN.md` §5.2).
enum ProfileRoute: Hashable {
    /// The clips saved without a name, in the order "Needs a name" opened them.
    case needsAName([UUID])
    /// A gallery row's clips: the gallery's filter, narrowed to the row's day and trick.
    case gallery(TrickGallery.Scope)
    /// A saved clip, played full screen, among the clips a swipe sideways reaches: its row's grid
    /// in the grid's order, as it was when the clip was opened.
    case clip(UUID, among: [UUID])
    /// Every achievement as tiles: the achievements carousel's "Show More".
    case achievements
}

/// The Profile tab (`docs/PROFILE_DESIGN.md` §5): the root pager's first page, and the one the app
/// opens on once a clip is saved (`MainTab.landing`), computed on the device from the clip library
/// and never sent anywhere. One scrolling page under the same "Turnip" wordmark header Home leads
/// with: "Needs a name" while any saved clip has no name, a carousel of the achievements each trick
/// has earned, and the gallery, grouped by trick and by date as the user chooses. Its pushed
/// screens own the full screen, so `RootTabView` hides the floating bar and stops the pager while
/// `path` holds one.
struct ProfileView: View {
    @ObservedObject var library: ClipLibrary
    @ObservedObject var vocabulary: VocabularyStore
    let videoLibrary: VideoLibraryViewModel
    @Binding var path: [ProfileRoute]
    /// Opens the Settings sheet (`RootTabView`), from the gear in the Profile's bar.
    let openSettings: () -> Void
    /// iPhone Duo's shape, for the screens pushed from here (`ProfileScreenShape`).
    let screenShape: ProfileScreenShape

    @State private var filter: TrickGallery.Filter = .mine
    @AppStorage("profile.gallery.groupsByDate") private var groupsByDate = true
    @AppStorage("profile.gallery.groupsByTrick") private var groupsByTrick = true
    @Environment(\.scenePhase) private var scenePhase

    /// The page's side margin, which the achievements carousel scrolls out past to the screen's
    /// edges.
    private static let margin: CGFloat = 16
    private static let achievementCardWidth: CGFloat = 160

    var body: some View {
        NavigationStack(path: $path) {
            page
                // Never drawn — the wordmark header stands in for it, as on Home — but still the
                // page's name on the back button of a screen pushed from here.
                .navigationTitle("Profile")
                // Inline: inside the root pager a large title loses the bar's leading margin.
                .navigationBarTitleDisplayMode(.inline)
                .modifier(ProfileNavigationBar(showSettings: openSettings))
                .navigationDestination(for: ProfileRoute.self, destination: destination(for:))
        }
        // A newer vocabulary can merge two names' counts without the library changing.
        .onAppear { library.refreshEarned() }
        .onChange(of: vocabulary.current) { _ in library.refreshEarned() }
        // Points saved clips at their videos on this device: after a restore onto a new iPhone the
        // videos arrive from iCloud Photos over time, so it runs again whenever the app comes back.
        .task { await library.relinkAssetsIfDue() }
        .onChange(of: scenePhase) { phase in
            guard phase == .active else { return }
            Task { await library.relinkAssetsIfDue() }
        }
    }

    private var progress: [TrickProgress] {
        let counts = Achievements.counts(
            of: library.clips, vocabulary: vocabulary.current, calendar: .autoupdatingCurrent)
        return Achievements.progress(counts: counts, earned: library.earned, vocabulary: vocabulary.current)
    }

    private var sections: [TrickGallery.Section] {
        TrickGallery.sections(
            of: library.clips, filter: filter,
            grouping: TrickGallery.Grouping(byDate: groupsByDate, byTrick: groupsByTrick),
            vocabulary: vocabulary.current, calendar: .autoupdatingCurrent)
    }

    private var page: some View {
        ScrollView {
            // Scroll content, not chrome, as on Home: it leads the page and scrolls away with it.
            HomeHeader()
            VStack(alignment: .leading, spacing: 28) {
                privacyNote
                if library.clips.isEmpty && library.earned.isEmpty {
                    emptyState
                } else {
                    needsAName
                    achievements
                    gallery
                }
            }
            .padding(.horizontal, Self.margin)
            .padding(.top, 8)
            // The floating tab bar overlays this page rather than reserving space for itself.
            .floatingTabBarClearance()
        }
        .accessibilityIdentifier("profile")
    }

    private var privacyNote: some View {
        Label("Your Profile stays on this iPhone.", systemImage: "lock.fill")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("profile-privacy-note")
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "figure.gymnastics")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("No clips yet")
                .font(.headline)
            Text("Save clips from a video and name their tricks. Each trick's levels, reps and clips gather here.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("profile-empty")
    }

    // MARK: - Needs a name

    @ViewBuilder
    private var needsAName: some View {
        let unnamed = library.unnamedClips
        if !unnamed.isEmpty {
            NavigationLink(value: ProfileRoute.needsAName(unnamed.map(\.id))) {
                HStack(spacing: 12) {
                    Image(systemName: "tag")
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Needs a name")
                            .font(.headline)
                        Text(ProfileAccessibility.clipCount(unnamed.count))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .padding()
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ProfileAccessibility.needsANameLabel(count: unnamed.count))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("needs-a-name")
        }
    }

    // MARK: - Achievements

    /// A carousel of each trick's cards, the trick practiced most recently first, and "Show More"
    /// to every achievement as tiles (`AchievementsView`).
    private var achievements: some View {
        VStack(alignment: .leading, spacing: 12) {
            let progress = progress
            HStack(alignment: .firstTextBaseline) {
                sectionHeader("Achievements")
                Spacer(minLength: 0)
                if !progress.isEmpty {
                    NavigationLink("Show More", value: ProfileRoute.achievements)
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("achievements-show-more")
                }
            }
            if progress.isEmpty {
                Text("Name a clip of yourself to start that trick's levels.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(progress) { trick in
                            AchievementCard(progress: trick, kind: .level)
                                .frame(width: Self.achievementCardWidth)
                            if trick.repMilestone != nil {
                                AchievementCard(progress: trick, kind: .reps)
                                    .frame(width: Self.achievementCardWidth)
                            }
                        }
                    }
                    .padding(.horizontal, Self.margin)
                }
                // Out to the screen's edges, so a card scrolls off the side rather than being cut
                // at the page's margin; the first card still starts at it.
                .padding(.horizontal, -Self.margin)
                .accessibilityIdentifier("achievements-carousel")
            }
        }
    }

    // MARK: - Gallery

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionHeader("Gallery")
                Spacer(minLength: 0)
                galleryMenu
            }
            let sections = sections
            if sections.isEmpty {
                Text(filter == .mine ? "No named clips of yours yet." : "No named clips of someone else yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                // Lazy, as grouping by date can give hundreds of rows, each loading a still.
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            if let day = section.day {
                                Text(ProfileAccessibility.galleryDay(day))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityAddTraits(.isHeader)
                                    .accessibilityIdentifier("gallery-\(Self.dayIdentifier(day))-heading")
                            }
                            galleryRows(section.rows)
                        }
                    }
                }
            }
        }
    }

    /// Whose clips the gallery shows and how it groups them, in a menu beside its heading so they
    /// take no room of their own.
    private var galleryMenu: some View {
        Menu {
            Picker("Whose clips", selection: $filter) {
                Label("Me", systemImage: "person").tag(TrickGallery.Filter.mine)
                Label("Someone else", systemImage: "person.2").tag(TrickGallery.Filter.someoneElse)
            }
            .pickerStyle(.inline)
            .accessibilityIdentifier("gallery-filter")
            Section {
                Toggle(isOn: $groupsByDate) {
                    Label("Group by date", systemImage: "calendar")
                }
                .accessibilityIdentifier("gallery-group-by-date")
                Toggle(isOn: $groupsByTrick) {
                    Label("Group by trick", systemImage: "figure.gymnastics")
                }
                .accessibilityIdentifier("gallery-group-by-trick")
            }
        } label: {
            // Filled while it shows someone else's clips, as Home's filter glyph is while it
            // filters: with the filter inside the menu, nothing else on the page says so.
            Image(systemName: filter == .mine
                ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                .font(.title2)
                .touchTarget(insetBy: 10)
        }
        .accessibilityLabel("Gallery options")
        .accessibilityValue(ProfileAccessibility.galleryOptionsValue(
            filter: filter, grouping: TrickGallery.Grouping(byDate: groupsByDate, byTrick: groupsByTrick)))
        .accessibilityIdentifier("gallery-options")
    }

    private func galleryRows(_ rows: [TrickGallery.Row]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(rows) { row in
                galleryRow(row)
                if row.id != rows.last?.id { Divider().padding(.leading, 68) }
            }
        }
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func galleryRow(_ row: TrickGallery.Row) -> some View {
        let title = ProfileAccessibility.galleryRowTitle(row)
        return NavigationLink(value: ProfileRoute.gallery(row.scope)) {
            HStack(spacing: 12) {
                if let newest = row.clips.first {
                    LibraryClipThumbnail(clip: newest)
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(.semibold))
                    Text(ProfileAccessibility.clipCount(row.clips.count))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ProfileAccessibility.galleryRowLabel(title: title, count: row.clips.count))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(Self.identifier(of: row.scope))
    }

    /// `gallery-trick-gainer` grouped by trick alone, `gallery-day-2026-12-01` by date alone,
    /// `gallery-day-2026-12-01-trick-gainer` by both, `gallery-all` by neither.
    private static func identifier(of scope: TrickGallery.Scope) -> String {
        let parts = [
            scope.day.map(dayIdentifier),
            scope.trickKey.map { "trick-" + Trick(key: $0, name: $0).identifier }
        ].compactMap { $0 }
        return "gallery-" + (parts.isEmpty ? "all" : parts.joined(separator: "-"))
    }

    private static func dayIdentifier(_ day: DateComponents) -> String {
        String(format: "day-%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Destinations

    @ViewBuilder
    private func destination(for route: ProfileRoute) -> some View {
        switch route {
        case .needsAName(let ids):
            LibraryNamingView(
                clipIDs: ids, library: library, vocabulary: vocabulary, close: pop, shape: screenShape)
        case .gallery(let scope):
            TrickClipsView(
                scope: scope, library: library, vocabulary: vocabulary, videoLibrary: videoLibrary,
                open: { path.append(.clip($0, among: $1)) }, close: pop, shape: screenShape)
        case .clip(let id, let among):
            LibraryClipView(
                clipID: id, among: among, library: library, vocabulary: vocabulary, close: pop,
                shape: screenShape)
        case .achievements:
            AchievementsView(library: library, vocabulary: vocabulary, close: pop, shape: screenShape)
        }
    }

    private func pop() {
        if !path.isEmpty { path.removeLast() }
    }
}

/// One achievement card (`docs/PROFILE_DESIGN.md` §6): a trick's level, or the highest rep
/// milestone it has earned, with a bar toward the next step that reads from today's count.
struct AchievementCard: View {
    let progress: TrickProgress
    let kind: AchievementKind

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(progress.trick.title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(headline)
                .font(.title3.weight(.bold))
            ProgressView(value: fraction)
                .tint(kind == .level ? .accentColor : .orange)
            Text(value)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityIdentifier("achievement-\(progress.trick.identifier)-\(kind.rawValue)")
    }

    private var headline: String {
        switch kind {
        case .level: return String(localized: "Level \(progress.level)")
        case .reps: return String(localized: "\(progress.repMilestone ?? 0) reps")
        }
    }

    private var label: String {
        switch kind {
        case .level: return ProfileAccessibility.levelCardLabel(progress)
        case .reps: return ProfileAccessibility.repsCardLabel(progress, milestone: progress.repMilestone ?? 0)
        }
    }

    private var value: String {
        switch kind {
        case .level: return ProfileAccessibility.levelCardValue(progress)
        case .reps: return ProfileAccessibility.repsCardValue(progress)
        }
    }

    /// Today's count against the next step; a full bar at the top of the ladder.
    private var fraction: Double {
        switch kind {
        case .level:
            guard let next = progress.nextLevel else { return 1 }
            return min(Double(progress.sessions) / Double(next.sessions), 1)
        case .reps:
            guard let next = progress.nextRepMilestone else { return 1 }
            return min(Double(progress.reps) / Double(next), 1)
        }
    }
}

/// The Profile root's nav bar: the shared transparent wordmark bar (`WordmarkNavigationBar`) plus
/// the settings gear at its trailing end, placed with the same OS and iPhone Duo split
/// `HomeNavigationBar` uses — a real `ToolbarItem` on iOS 26 (inside the bar's own hit-testing
/// hierarchy), a corner overlay pre-26, and omitted on iPhone Duo where `RootTabView` draws the
/// gear outside the pages instead.
struct ProfileNavigationBar: ViewModifier {
    let showSettings: () -> Void
    @Environment(\.rootTopControlsOutsidePages) private var controlsOutsidePages

    func body(content: Content) -> some View {
        let bar = content.modifier(WordmarkNavigationBar())
        if #available(iOS 26.0, *) {
            bar.toolbar {
                if !controlsOutsidePages {
                    ToolbarItem(placement: .topBarTrailing) {
                        SettingsToolbarButton(action: showSettings)
                    }
                }
            }
        } else {
            bar.overlay(alignment: .topTrailing) {
                if !controlsOutsidePages {
                    HomeSettingsButton(action: showSettings)
                        .screenHeaderItemPlacement(hangsFromStatusBar: false)
                }
            }
        }
    }
}
