import SwiftUI

/// A gallery row's clips (`docs/PROFILE_DESIGN.md` §7): a grid of the gallery's tiles, newest first,
/// under the filter the gallery had when it opened and the row's day and trick, with as many columns
/// as Home's grid fits across the same width (`GalleryGrid`). A tile opens the Clip view, which
/// swipes through the grid's clips.
///
/// "Select" turns the grid into a selection, as Photos does: a tile tap marks or unmarks it, the
/// back button stands down until "Cancel", and a bar along the bottom removes the marked clips
/// from the Profile together, asking first whether their videos leave Photos too.
///
/// "Same Trick As…" (`TrickSynonymSheet`), on a row of one trick, marks it as one with another; the
/// screen then shows the two together, under the name the user kept.
struct TrickClipsView: View {
    private enum SelectionMode: Equatable {
        case none
        case delete
        case spinach
    }

    let scope: TrickGallery.Scope
    @ObservedObject var library: ClipLibrary
    @ObservedObject var vocabulary: VocabularyStore
    let videoLibrary: VideoLibraryViewModel
    /// Pushes the Clip view for a tile, with the grid's clips in its order for the view to swipe
    /// through.
    let open: (_ clip: UUID, _ among: [UUID]) -> Void
    /// Pops back once removing has left the grid no clip.
    let close: () -> Void
    /// iPhone Duo's shape (`ProfileScreenShape`): the top controls go down the vertical bar
    /// instead, and the bar's items go in a row under the bar beside the status UI's corner block.
    @ObservedObject var shape: ProfileScreenShape

    @State private var selectionMode: SelectionMode = .none
    @State private var selection: Set<UUID> = []
    @State private var spinachSelection: [UUID] = []
    @State private var spinachResolution: SpinachResolutionProgress?
    @State private var spinachResolveTask: Task<Void, Never>?
    @State private var spinachSession: SpinachSession?
    @State private var spinachFailure: String?
    @State private var showsSpinachSavedNotice = false
    @State private var removalPrompt: LibraryClipRemovalPrompt?
    @State private var removalFailure: String?
    /// The trick "Same Trick As…" is open for: setting it presents the sheet, which is handed it.
    /// Held while the sheet is up, as a merge or a separate made in it changes `row` under it.
    @State private var synonymSheetTrick: Trick?
    /// The trick this one was merged into on this screen, which it shows from then on.
    @State private var mergedKey: String?

    private static let spinachGreen = Color(red: 0.188, green: 0.820, blue: 0.345)

    private var verticalBar: VerticalBar? { shape.verticalBar }
    private var statusCorner: StatusCorner? { shape.statusCorner }
    private var isSelecting: Bool { selectionMode != .none }

    private var currentScope: TrickGallery.Scope {
        TrickGallery.Scope(filter: scope.filter, day: scope.day, trickKey: mergedKey ?? scope.trickKey)
    }

    /// Read from the library each time, so a clip renamed or deleted on the Clip view leaves this
    /// grid when it comes back.
    private var row: TrickGallery.Row? {
        TrickGallery.row(
            for: currentScope, of: library.clips, vocabulary: vocabulary.current, calendar: .autoupdatingCurrent)
    }

    /// The grid's trick and day, "Gainer · 1 Dec 2026". The trick's own spelling once the grid has
    /// a clip of it; its key otherwise.
    private var rowTitle: String {
        let trick = row?.trick ?? currentScope.trickKey.map { Trick(key: $0, name: $0) }
        return ProfileAccessibility.galleryTitle(trick: trick, day: currentScope.day)
    }

    /// Every trick the user's clips resolve to, under either filter, the gallery's order.
    private var ownTricks: [Trick] {
        var seen = Set<String>()
        return TrickGallery.Filter.allCases
            .flatMap { TrickGallery.groups(of: library.clips, filter: $0, vocabulary: vocabulary.current) }
            .map(\.trick)
            .filter { seen.insert($0.key).inserted }
    }

    /// The marked clips still in the grid: one renamed away or deleted meanwhile drops out.
    private var selectedClips: [LibraryClip] {
        row?.clips.filter { selection.contains($0.id) } ?? []
    }

    /// Selected Spinach clips still in the grid, preserving the user's tap order.
    private var selectedSpinachClips: [LibraryClip] {
        guard let row else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: row.clips.map { ($0.id, $0) })
        return spinachSelection.compactMap { byID[$0] }
    }

    private var title: String {
        switch selectionMode {
        case .none:
            return rowTitle
        case .delete:
            return selectedClips.isEmpty
                ? String(localized: "Select Clips") : String(localized: "\(selectedClips.count) Selected")
        case .spinach:
            let count = selectedSpinachClips.count
            return count == 0
                ? String(localized: "Spinach") : String(localized: "\(count) Selected")
        }
    }

    var body: some View {
        gridBody
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            // Hidden while selecting, as Photos hides it: "Cancel" is the way out of a selection.
            .navigationBarBackButtonHidden(isSelecting || verticalBar != nil)
            .toolbar { toolbarContent }
            .verticalBarSlotControls(in: shape.controls, refreshingOn: verticalBarState) { state in
                verticalBarControls(for: state)
            }
            .statusCornerRow(row == nil ? nil : statusCorner) { statusCornerControls }
            .safeAreaInset(edge: .bottom) { bottomBar }
            .overlay(alignment: .top) { spinachSavedNoticeOverlay }
            .libraryClipRemovalDialog($removalPrompt, remove: remove)
            .sheet(item: $synonymSheetTrick) { trick in
                TrickSynonymSheet(
                    trick: trick, ownTricks: ownTricks, vocabulary: vocabulary,
                    merged: { mergedKey = $0.key }, separated: afterSeparating)
            }
            .fullScreenCover(
                item: Binding(
                    get: { spinachSession },
                    set: { if $0 == nil { dismissSpinachSession() } }
                )
            ) { session in
                SpinachView(
                    session: session,
                    libraryViewModel: videoLibrary,
                    initialThumbnails: [:],
                    onDismiss: { saved in
                        dismissSpinachSession(clearSelection: saved)
                    }
                )
            }
            .errorAlert("Couldn't delete the videos", message: $removalFailure)
            .errorAlert("Couldn't open Spinach", message: $spinachFailure)
            .onDisappear { cancelSpinachResolution() }
            .accessibilityIdentifier("trick-clips")
    }

    @ViewBuilder
    private var gridBody: some View {
        if let row {
            GeometryReader { geometry in
                ScrollView {
                    if selectionMode == .spinach && selectedSpinachClips.isEmpty {
                        Text("Select clips to patch together")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal)
                            .padding(.top, 4)
                            .accessibilityIdentifier("trick-clips-spinach-hint")
                    }
                    let columns = GalleryGrid.columns(forWidth: geometry.size.width)
                    LazyVGrid(columns: columns, spacing: GalleryGrid.spacing) {
                        ForEach(row.clips) { clip in
                            tile(for: clip, in: row)
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(ProfileAccessibility.galleryRowLabel(title: rowTitle, count: row.clips.count))
            }
        } else {
            Text(currentScope.trickKey == nil ? "No clips." : "No clips of this trick.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if verticalBar == nil, statusCorner == nil, row != nil {
            if !isSelecting {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: startSpinachSelecting) {
                        Image(systemName: "leaf.fill")
                            .foregroundStyle(Self.spinachGreen)
                    }
                    .accessibilityLabel("Spinach")
                    .accessibilityIdentifier("trick-clips-spinach")
                }
                if #available(iOS 26.0, *) {
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                }
            }
            if !isSelecting, row?.trick != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: showSynonyms) {
                        Image(systemName: "arrow.triangle.merge")
                    }
                    .accessibilityLabel("Same Trick As…")
                    .accessibilityIdentifier("trick-clips-same-as")
                }
                if #available(iOS 26.0, *) {
                    // Two pieces of glass rather than one shared capsule.
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: toggleSelecting) {
                    Text(isSelecting ? "Cancel" : "Select")
                }
                .accessibilityIdentifier("trick-clips-select")
            }
        }
    }

    @ViewBuilder
    private func verticalBarControls(for state: VerticalBarState) -> some View {
        // The back button stands down while selecting here too.
        if !state.isSelecting {
            ScrimIconButton(systemImage: "chevron.backward", accessibilityLabel: "Back to Profile", action: close)
                .accessibilityIdentifier("trick-clips-back")
        }
        if state.hasClips && !state.isSelecting {
            ScrimIconButton(
                systemImage: "leaf.fill", accessibilityLabel: "Spinach",
                tint: Self.spinachGreen, action: startSpinachSelecting)
            .accessibilityIdentifier("trick-clips-spinach")
        }
        if state.hasTrick && !state.isSelecting {
            ScrimIconButton(
                systemImage: "arrow.triangle.merge", accessibilityLabel: "Same Trick As…",
                action: showSynonyms)
            .accessibilityIdentifier("trick-clips-same-as")
        }
        if state.hasClips {
            // Glyphs here, as the column is too narrow for the bar's words at larger text.
            ScrimIconButton(
                systemImage: state.isSelecting ? "xmark" : "checkmark.circle",
                accessibilityLabel: state.isSelecting ? "Cancel" : "Select",
                action: toggleSelecting)
            .accessibilityIdentifier("trick-clips-select")
        }
    }

    @ViewBuilder
    private var statusCornerControls: some View {
        if !isSelecting {
            ScrimIconButton(
                systemImage: "leaf.fill", accessibilityLabel: "Spinach",
                tint: Self.spinachGreen, action: startSpinachSelecting)
            .accessibilityIdentifier("trick-clips-spinach")
        }
        if !isSelecting, row?.trick != nil {
            ScrimIconButton(
                systemImage: "arrow.triangle.merge", accessibilityLabel: "Same Trick As…",
                action: showSynonyms)
            .accessibilityIdentifier("trick-clips-same-as")
        }
        ScrimTextButton(isSelecting ? "Cancel" : "Select", action: toggleSelecting)
            .accessibilityIdentifier("trick-clips-select")
    }

    @ViewBuilder
    private var bottomBar: some View {
        switch selectionMode {
        case .none:
            EmptyView()
        case .delete:
            removalBar
        case .spinach:
            SpinachSelectionBar(
                selectedCount: selectedSpinachClips.count,
                canPatch: selectedSpinachClips.count >= 2 && spinachResolution == nil,
                resolution: spinachResolution,
                onClear: clearSpinachSelection,
                onPatch: startSpinachPatch,
                onCancelResolution: cancelSpinachResolution
            )
        }
    }

    @ViewBuilder
    private var spinachSavedNoticeOverlay: some View {
        if showsSpinachSavedNotice {
            GlassNoticeView(
                message: "Saved to Photos",
                isPresented: $showsSpinachSavedNotice
            )
            .padding(.top, 12)
            .accessibilityIdentifier("spinach-saved-notice")
        }
    }

    /// What the vertical bar's controls show.
    private struct VerticalBarState: Equatable {
        let isSelecting: Bool
        let hasClips: Bool
        /// Whether the grid is one trick's, which "Same Trick As…" needs.
        let hasTrick: Bool
    }

    private var verticalBarState: VerticalBarState {
        let current = row
        return VerticalBarState(isSelecting: isSelecting, hasClips: current != nil, hasTrick: current?.trick != nil)
    }

    /// One button whichever the mode, so a tile keeps its identity, and its loaded still, as the
    /// grid goes in and out of selecting.
    private func tile(for clip: LibraryClip, in row: TrickGallery.Row) -> some View {
        let isDeleteSelected = selection.contains(clip.id)
        let spinachOrder = selectedSpinachClips.firstIndex { $0.id == clip.id }.map { $0 + 1 }
        return Button {
            handleTileTap(clip, in: row)
        } label: {
            LibraryClipTile(
                clip: clip,
                selection: selectionMode == .delete ? isDeleteSelected : nil,
                showsSpinachBadge: selectionMode == .spinach,
                spinachOrder: selectionMode == .spinach ? spinachOrder : nil
            )
        }
        .buttonStyle(.plain)
        .disabled(spinachResolution != nil)
    }

    private func handleTileTap(_ clip: LibraryClip, in row: TrickGallery.Row) {
        switch selectionMode {
        case .none:
            open(clip.id, row.clips.map(\.id))
        case .delete:
            if selection.contains(clip.id) {
                selection.remove(clip.id)
            } else {
                selection.insert(clip.id)
            }
        case .spinach:
            guard spinachResolution == nil else { return }
            if let index = spinachSelection.firstIndex(of: clip.id) {
                spinachSelection.remove(at: index)
            } else {
                spinachSelection.append(clip.id)
            }
        }
    }

    private var removalBar: some View {
        let count = selectedClips.count
        let title = count == 0
            ? String(localized: "Delete") : String(localized: "Delete \(ProfileAccessibility.clipCount(count))")
        return Button(role: .destructive) {
            removalPrompt = LibraryClipRemovalPrompt(clips: selectedClips)
        } label: {
            Label(title, systemImage: "trash")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(count == 0)
        .padding()
        .background(.thinMaterial)
        .accessibilityIdentifier("trick-clips-delete")
    }

    private func showSynonyms() {
        synonymSheetTrick = row?.trick
    }

    /// A separate that leaves the merged trick with none of the user's clips undoes the merge made
    /// here: the grid goes back to the trick it opened on, and the sheet, about the other, closes.
    private func afterSeparating() {
        guard mergedKey != nil, row == nil else { return }
        mergedKey = nil
        synonymSheetTrick = nil
    }

    private func startSpinachSelecting() {
        selectionMode = .spinach
        selection = []
        spinachSelection = []
    }

    private func toggleSelecting() {
        if isSelecting {
            cancelSpinachResolution()
            selectionMode = .none
            selection = []
            spinachSelection = []
        } else {
            selectionMode = .delete
            selection = []
        }
    }

    private func clearSpinachSelection() {
        cancelSpinachResolution()
        spinachSelection = []
    }

    private func cancelSpinachResolution() {
        spinachResolveTask?.cancel()
        spinachResolveTask = nil
        spinachResolution = nil
    }

    private func startSpinachPatch() {
        let identifiers = selectedSpinachClips.map(\.exportAssetID)
        guard identifiers.count >= 2, spinachResolution == nil else { return }
        spinachFailure = nil
        spinachResolution = SpinachResolutionProgress(
            currentIndex: 0, totalCount: identifiers.count, phase: nil
        )
        spinachResolveTask = Task {
            defer {
                spinachResolution = nil
                spinachResolveTask = nil
            }
            do {
                let resolved = try await videoLibrary.resolveSpinachClips(identifiers: identifiers) { progress in
                    spinachResolution = progress
                }
                guard !Task.isCancelled else {
                    for source in resolved {
                        PhotoVideoResolver.deleteTemporaryExport(for: source.asset)
                    }
                    return
                }
                guard resolved.count >= 2 else {
                    for source in resolved {
                        PhotoVideoResolver.deleteTemporaryExport(for: source.asset)
                    }
                    spinachFailure = String(localized: "Select at least two available videos to patch together.")
                    return
                }
                spinachSession = SpinachSession(sources: resolved)
            } catch is CancellationError {
                // Cancelled by user.
            } catch {
                spinachFailure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func dismissSpinachSession(clearSelection: Bool = false) {
        if let session = spinachSession {
            for source in session.sources {
                PhotoVideoResolver.deleteTemporaryExport(for: source.asset)
            }
        }
        spinachSession = nil
        if clearSelection {
            spinachSelection = []
            selectionMode = .none
            showsSpinachSavedNotice = true
        }
    }

    /// Removes the clips that were marked when Delete was tapped, after their videos when those
    /// go too. Videos Photos didn't delete — the user declined its confirmation — keep every clip
    /// as well, and the selection. With no clip left in the grid the screen goes back; otherwise
    /// the grid leaves selecting.
    private func remove(_ removed: [LibraryClip], alsoFromPhotos: Bool) {
        Task {
            do {
                guard try await LibraryClipRemoval(library: library).remove(removed, alsoFromPhotos: alsoFromPhotos)
                else { return }
            } catch {
                removalFailure = error.localizedDescription
                return
            }
            selectionMode = .none
            selection = []
            if row == nil {
                close()
            }
        }
    }
}

/// A gallery tile: the clip's still, its length over a scrim, and a mark on a clip of someone else.
/// While its grid is selecting, a check circle in the bottom corner says whether it's marked; in
/// Spinach mode a green numbered badge marks the tap order for patching.
struct LibraryClipTile: View {
    let clip: LibraryClip
    /// Whether the tile is marked, while its grid is selecting for deletion; `nil` otherwise.
    var selection: Bool?
    /// Whether Spinach selection mode is active on the grid.
    var showsSpinachBadge = false
    /// 1-based tap order when selected for Spinach patching, or `nil` when unselected.
    var spinachOrder: Int?

    private static let spinachGreen = Color(red: 0.188, green: 0.820, blue: 0.345)

    @State private var isInPhotos = true

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { LibraryClipThumbnail(clip: clip) }
            .overlay {
                if selection == true {
                    Color.white.opacity(0.25)
                }
            }
            .overlay {
                if spinachOrder != nil {
                    Rectangle().strokeBorder(Self.spinachGreen, lineWidth: 3)
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text(ClipDurationFormatter.string(from: clip.duration))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(6)
            }
            .overlay(alignment: .topTrailing) {
                if !clip.isMe && !showsSpinachBadge {
                    Image(systemName: "person.2.fill")
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(.black.opacity(0.55), in: Circle())
                        .padding(6)
                }
            }
            .overlay(alignment: .topTrailing) {
                if showsSpinachBadge {
                    spinachBadge
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let selection {
                    Image(systemName: selection ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, selection ? Color.accentColor : Color.black.opacity(0.3))
                        .padding(6)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ProfileAccessibility.tileLabel(
                clip,
                spokenDuration: ClipDurationFormatter.accessibilityString(from: clip.duration),
                date: clip.recordedAt.formatted(date: .abbreviated, time: .omitted),
                isInPhotos: isInPhotos))
            .accessibilityAddTraits(
                (selection == true || spinachOrder != nil) ? [.isButton, .isSelected] : .isButton
            )
            .accessibilityHint(tileAccessibilityHint)
            .accessibilityIdentifier("library-clip-tile")
            .task(id: clip.exportAssetID) { isInPhotos = LibraryClipMedia.asset(for: clip) != nil }
    }

    private var tileAccessibilityHint: Text {
        if showsSpinachBadge {
            return spinachOrder != nil
                ? Text("Removes the clip from Spinach selection")
                : Text("Adds the clip to Spinach selection")
        }
        return selection == nil ? Text("Opens the clip") : Text("Marks the clip for deleting")
    }

    private var spinachBadge: some View {
        ZStack {
            if let spinachOrder {
                Circle()
                    .fill(Self.spinachGreen)
                Text("\(spinachOrder)")
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.black)
            } else {
                Circle()
                    .fill(Color.black.opacity(0.42))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5))
            }
        }
        .frame(width: 24, height: 24)
        .padding(6)
    }
}
