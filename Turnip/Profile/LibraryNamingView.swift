import AVFoundation
import SwiftUI

/// "Needs a name" (`docs/PROFILE_DESIGN.md` §4.1, `docs/UIUX.md` § "Name Clips"): Name Clips'
/// naming for clips already saved without names. One clip at a time on a looping card, the same
/// naming controls under it, and "Skip" / "Next" paging with the same slide a swipe plays. The
/// clips are already in Photos, so there is no save: names go to the clip library as they are
/// given, and the last clip's button is "Done".
///
/// Pages through the clips that needed a name when it opened, so a clip named here stays on screen
/// rather than leaving the pager under the user's finger. The pager owns every horizontal drag;
/// the back chevron is the only way back. The trash across from it removes the clip on screen
/// from the Profile, asking first whether its video leaves Photos too, and the next clip takes
/// its place.
struct LibraryNamingView: View {
    let clipIDs: [UUID]
    @ObservedObject var library: ClipLibrary
    @ObservedObject var vocabulary: VocabularyStore
    let close: () -> Void
    /// iPhone Duo's shape (`ProfileScreenShape`): the top controls go down the vertical bar
    /// instead, and the trash goes in a row under the bar beside the status UI's corner block.
    @ObservedObject var shape: ProfileScreenShape
    var outbox: ContributionOutbox = .shared

    @State private var index = 0
    @State private var dragOffset: CGFloat = 0
    @State private var dragAxis: Axis?
    @State private var settle = BrowseSwipe.Settle()
    @State private var draft = ""
    @State private var editedClipIDs: Set<UUID> = []
    @FocusState private var isFieldFocused: Bool
    @State private var screenSize: CGSize = .zero
    /// From the keyboard's show until its hide has finished. This screen gets the keyboard as a
    /// smaller page, not as a safe area the card's reader can ignore, and the keyboard leaves
    /// after focus does: a swipe or return on an empty field drops focus and brings the bar back
    /// while the keyboard is still up. So the card holds until the keyboard has gone.
    @State private var isKeyboardShown = false
    @State private var removalPrompt: LibraryClipRemovalPrompt?
    @State private var removalFailure: String?
    private var verticalBar: VerticalBar? { shape.verticalBar }
    private var statusCorner: StatusCorner? { shape.statusCorner }

    private static let slide: Animation = .easeInOut(duration: 0.3)

    /// A clip deleted elsewhere meanwhile drops out.
    private var clips: [LibraryClip] { clipIDs.compactMap(library.clip) }
    private var isLast: Bool { index >= clips.count - 1 }
    private var cardSide: CGFloat { NameClipsLayout.cardSide(for: screenSize) }

    var body: some View {
        Group {
            if clips.isEmpty {
                Text("Every clip has a name.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                pager
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { screenSize = proxy.size }
                    .onChange(of: proxy.size) { size in
                        let isTyping = isFieldFocused || isKeyboardShown
                        if NameClipsLayout.acceptsMeasurement(size, over: screenSize, isTyping: isTyping) {
                            screenSize = size
                        }
                    }
            }
            .ignoresSafeArea(.keyboard)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardShown = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            isKeyboardShown = false
        }
        .navigationTitle(clips.isEmpty ? "" : String(localized: "\(index + 1) of \(clips.count)"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar { toolbar }
        .verticalBarSlotControls(in: shape.controls, refreshingOn: clips.isEmpty) { isEmpty in
            backButton
            if !isEmpty { removeButton }
        }
        .statusCornerRow(clips.isEmpty ? nil : statusCorner) { removeButton }
        .libraryClipRemovalDialog($removalPrompt, remove: remove)
        .errorAlert("Couldn't delete the video", message: $removalFailure)
        // As on Name Clips, the bar gives its room to the naming controls while the name field
        // has focus, and comes back once the keyboard goes.
        .safeAreaInset(edge: .bottom) {
            if !clips.isEmpty && !isFieldFocused {
                PrimaryActionBar(primaryTitle) {
                    if isLast {
                        commitDraft()
                        flushEditedClips()
                        close()
                    } else {
                        go(to: index + 1)
                    }
                }
                .accessibilityIdentifier("needs-a-name-primary")
            }
        }
        .onDisappear {
            commitDraft()
            flushEditedClips()
        }
        .accessibilityIdentifier("needs-a-name-screen")
    }

    /// None on iPhone Duo, where the items go down the vertical bar (`verticalBarSlotControls`),
    /// and no trash beside the status UI's corner block, which goes under the bar instead
    /// (`statusCornerRow`).
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if verticalBar == nil {
            if #available(iOS 26.0, *) {
                // The chevron and the trash are glass already; the bar's own glass behind them
                // would double it.
                ToolbarItem(placement: .navigationBarLeading) { backButton }
                    .sharedBackgroundVisibility(.hidden)
                if !clips.isEmpty, statusCorner == nil {
                    ToolbarItem(placement: .topBarTrailing) { removeButton }
                        .sharedBackgroundVisibility(.hidden)
                }
            } else {
                ToolbarItem(placement: .navigationBarLeading) { backButton }
                if !clips.isEmpty, statusCorner == nil {
                    ToolbarItem(placement: .topBarTrailing) { removeButton }
                }
            }
        }
    }

    private var backButton: some View {
        ScrimIconButton(systemImage: "chevron.backward", accessibilityLabel: "Back to Profile") {
            commitDraft()
            flushEditedClips()
            close()
        }
        .accessibilityIdentifier("needs-a-name-back")
    }

    private var removeButton: some View {
        ScrimIconButton(systemImage: "trash", accessibilityLabel: "Remove clip") {
            removalPrompt = currentClip.map { LibraryClipRemovalPrompt(clips: [$0]) }
        }
        .accessibilityIdentifier("needs-a-name-remove")
    }

    /// `LocalizedStringKey`, matching `PrimaryActionBar`: the three titles are literals,
    /// so they localize as keys rather than through `String(localized:)` wrappers.
    private var primaryTitle: LocalizedStringKey {
        if isLast { return "Done" }
        let hasName = clips.indices.contains(index) && !(clips[index].names.isEmpty && draft.isBlank)
        return hasName ? "Next" : "Skip"
    }

    // MARK: - Pager

    private var pager: some View {
        GeometryReader { proxy in
            ZStack {
                ForEach(Array(clips.enumerated()), id: \.element.id) { offset, clip in
                    if abs(offset - index) <= 1 {
                        page(for: clip, isCurrent: offset == index)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .offset(x: CGFloat(offset - index) * proxy.size.width + dragOffset)
                    }
                }
            }
            .animation(for: settle)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            .contentShape(Rectangle())
            .simultaneousGesture(pagingGesture)
        }
        .clipped()
    }

    private func page(for clip: LibraryClip, isCurrent: Bool) -> some View {
        ScrollViewReader { scroller in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 16) {
                    LibraryClipPlayer(clip: clip, videoGravity: .resizeAspectFill, isActive: isCurrent)
                        .frame(width: cardSide, height: cardSide)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel(String(localized: "Clip \(index + 1) of \(clips.count)"))
                    ClipNamingFields(
                        names: clip.names, isMe: clip.isMe,
                        suggested: PersonalLayer.shared.suggestions(
                            forSaved: clip, used: library.namesUsed(alongside: clip)
                        ).withRecent(library.recentNames),
                        vocabulary: vocabulary.current, draft: isCurrent ? $draft : .constant(""),
                        isFieldFocused: $isFieldFocused, isEnabled: isCurrent, commitDraft: commitDraft,
                        actions: actions(for: clip.id))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .namingFieldsScrollTarget()
                }
                .padding(.horizontal, NameClipsLayout.horizontalInset)
                .padding(.top, 8)
                .padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .modifier(NamingFieldsAboveKeyboard(
                scroller: scroller, isFieldFocused: isFieldFocused,
                isCurrent: isCurrent, namesCount: clip.names.count))
        }
    }

    private var pagingGesture: some Gesture {
        DragGesture(minimumDistance: 20)
            .onChanged { value in
                if dragAxis == nil {
                    dragAxis = abs(value.translation.width) > abs(value.translation.height) ? .horizontal : .vertical
                }
                guard dragAxis == .horizontal else { return }
                dragOffset = BrowseSwipe.pageOffset(
                    translation: value.translation.width, hasPrevious: index > 0, hasNext: !isLast)
            }
            .onEnded { value in
                defer { dragAxis = nil }
                guard dragAxis == .horizontal else { return }
                let direction = BrowseSwipe.commit(
                    translation: value.translation.width,
                    predictedTranslation: value.predictedEndTranslation.width,
                    hasPrevious: index > 0, hasNext: !isLast)
                switch direction {
                case .next: go(to: index + 1)
                case .previous: go(to: index - 1)
                case nil: settle.play(Self.slide) { dragOffset = 0 }
                }
            }
    }

    /// The one entry point the swipe and the button share: commits what is typed to the clip being
    /// left, then slides to `target`.
    private func go(to target: Int) {
        guard clips.indices.contains(target) else { return }
        commitDraft()
        flushEditedClips()
        settle.play(Self.slide) {
            index = target
            dragOffset = 0
        }
    }

    // MARK: - Removing

    private var currentClip: LibraryClip? {
        clips.indices.contains(index) ? clips[index] : nil
    }

    /// Removes the clip the trash was tapped on, the one on screen. The clips after it close up,
    /// so the next one slides into its place, or the one before when it was the last; with none
    /// left the screen goes back. What was typed for it goes with it.
    private func remove(_ removed: [LibraryClip], alsoFromPhotos: Bool) {
        Task {
            do {
                guard try await LibraryClipRemoval(library: library).remove(removed, alsoFromPhotos: alsoFromPhotos)
                else { return }
            } catch {
                removalFailure = error.localizedDescription
                return
            }
            draft = ""
            guard !clips.isEmpty else {
                close()
                return
            }
            withAnimation(Self.slide) {
                index = min(index, clips.count - 1)
                dragOffset = 0
            }
        }
    }

    // MARK: - Naming

    private func actions(for id: UUID) -> ClipNamingActions {
        ClipNamingActions(
            add: {
                library.addName($0, origin: $1, to: id)
                editedClipIDs.insert(id)
            },
            remove: {
                library.removeName($0, from: id)
                editedClipIDs.insert(id)
            },
            replace: {
                library.replaceName($0, with: $1, in: id)
                editedClipIDs.insert(id)
            },
            setIsMe: { setIsMe($0, for: id) })
    }

    /// As on Name Clips, a choice on a video's first clip here carries to its later clips here that
    /// still read the way the first one did.
    private func setIsMe(_ isMe: Bool, for id: UUID) {
        guard let clip = library.clip(id) else { return }
        let sameVideo = clips.filter { $0.sourceAssetID == clip.sourceAssetID }
        if sameVideo.first?.id == id {
            for other in sameVideo.dropFirst() where other.isMe == clip.isMe {
                library.setIsMe(isMe, for: other.id)
                editedClipIDs.insert(other.id)
            }
        }
        library.setIsMe(isMe, for: id)
        editedClipIDs.insert(id)
    }

    /// A name typed and left without pressing return still counts as given.
    private func commitDraft() {
        guard clips.indices.contains(index), !draft.isBlank else { return }
        let id = clips[index].id
        library.addName(draft, origin: .typed, to: id)
        editedClipIDs.insert(id)
        draft = ""
    }

    /// Queues any clips named or edited here for background contribution when contributing is on.
    private func flushEditedClips() {
        let ids = editedClipIDs
        guard !ids.isEmpty else { return }
        editedClipIDs.removeAll()
        let outbox = self.outbox
        let library = self.library
        Task { await outbox.enqueueEditedClips(ids, from: library) }
    }
}

private extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
