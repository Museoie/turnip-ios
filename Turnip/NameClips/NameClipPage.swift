import SwiftUI

/// The size of Name Clips' card, worked out once from the screen and never from the page's
/// content, so a swipe, a name added, a "did you mean" line or the keyboard can't move it.
enum NameClipsLayout {
    static let horizontalInset: CGFloat = 16
    /// Room kept under the card for the naming controls before the card gives up height: the
    /// field, a row of suggestions, and who's in it. More controls than that scroll rather than
    /// shrink the card.
    static let controlsReserve: CGFloat = 240
    static let minimumSide: CGFloat = 220

    /// The card's side for a page `size` points large, measured above the bottom bar and
    /// without the keyboard: the width less its insets, unless that leaves less than
    /// `controlsReserve` below it.
    static func cardSide(for size: CGSize) -> CGFloat {
        let byWidth = size.width - 2 * horizontalInset
        let byHeight = size.height - controlsReserve
        return max(min(byWidth, byHeight), min(minimumSide, byWidth))
    }

    /// Whether a new measurement of the page replaces `current` as the size the card is worked
    /// out from. The page's first measurements come before it settles (a pushed page is
    /// measured before its bottom bar arrives), so the card follows every one — except while
    /// `isTyping`, when nothing the keyboard brings, such as a bar stepping aside for it, may
    /// resize the card. A new width always counts.
    static func acceptsMeasurement(_ size: CGSize, over current: CGSize, isTyping: Bool) -> Bool {
        !isTyping || current == .zero || size.width != current.width
    }
}

/// Keeps a naming page's controls above the keyboard while its name field has focus: the view
/// marked `namingFieldsScrollTarget()`, from the names given down to who's in it, scrolls up once
/// the keyboard has moved the page's bottom edge, and again as a name added while typing grows
/// the chips above the field. Name Clips and Needs a name share it, so the card scrolls up with
/// the page rather than shrinking on either.
struct NamingFieldsAboveKeyboard: ViewModifier {
    static let targetID = "naming-fields"

    let scroller: ScrollViewProxy
    let isFieldFocused: Bool
    /// False for a page beside the current one, which never scrolls.
    let isCurrent: Bool
    let namesCount: Int

    func body(content: Content) -> some View {
        content
            .onChange(of: isFieldFocused) { focused in
                guard focused, isCurrent else { return }
                // After the keyboard's own animation has moved the page's bottom edge up.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { scrollToFields() }
            }
            .onChange(of: namesCount) { _ in
                guard isFieldFocused, isCurrent else { return }
                scrollToFields()
            }
    }

    private func scrollToFields() {
        withAnimation(.easeOut(duration: 0.25)) {
            scroller.scrollTo(Self.targetID, anchor: .bottom)
        }
    }
}

extension View {
    /// Marks a page's naming controls as what `NamingFieldsAboveKeyboard` keeps above the
    /// keyboard, with a little room between who's in it and the keyboard.
    func namingFieldsScrollTarget() -> some View {
        padding(.bottom, 8).id(NamingFieldsAboveKeyboard.targetID)
    }
}

/// One clip's page on Name Clips: its card on top at the screen's fixed size, and under it the
/// trick-name field, the names given as removable chips, suggestions, and who is in the clip.
/// The page scrolls, so the keyboard moves the controls into view instead of squeezing the
/// card — but not while a swipe is paging, which holds it still.
struct NameClipPage: View {
    let item: ClipListItem
    let cardSide: CGFloat
    @ObservedObject var viewModel: ClipListViewModel
    let vocabulary: TrickVocabulary
    @Binding var draft: String
    var isFieldFocused: FocusState<Bool>.Binding
    let isCurrent: Bool
    let isCardPlaying: Bool
    let isCardHidden: Bool
    /// True while a horizontal swipe is paging between clips: the page's own scroll stops, so
    /// the swipe slides it sideways and never up or down too.
    let isPaging: Bool
    /// Asked on the card's tap: false while the touch is one the pager has read as a drag
    /// (`ClipCard.isTapEnabled`).
    let isCardTapEnabled: () -> Bool
    let commitDraft: () -> Void
    let openEditor: (CGRect, CGImage?, TimeInterval?) -> Void
    /// The card's VoiceOver actions for the swipe (`ClipCard.onPrevious`, `onNext`).
    let goToPrevious: (() -> Void)?
    let goToNext: (() -> Void)?

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 16) {
                    ClipCard(
                        item: item, side: cardSide, placement: .page, viewModel: viewModel, isPlaying: isCardPlaying,
                        isHidden: isCardHidden, onOpen: openEditor, onPrevious: goToPrevious, onNext: goToNext,
                        isTapEnabled: isCardTapEnabled)
                    VStack(alignment: .leading, spacing: 12) {
                        ClipNamingFields(
                            names: item.names, isMe: item.isMe, suggested: viewModel.suggestions(for: item),
                            vocabulary: vocabulary, draft: $draft, isFieldFocused: isFieldFocused,
                            isEnabled: isCurrent, commitDraft: commitDraft, actions: namingActions)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .namingFieldsScrollTarget()
                }
                .padding(.horizontal, NameClipsLayout.horizontalInset)
                .padding(.top, 8)
                .padding(.bottom, 16)
            }
            .scrollDisabled(isPaging)
            .scrollDismissesKeyboard(.interactively)
            .modifier(NamingFieldsAboveKeyboard(
                scroller: scroller, isFieldFocused: isFieldFocused.wrappedValue,
                isCurrent: isCurrent, namesCount: item.names.count))
        }
    }

    private var namingActions: ClipNamingActions {
        ClipNamingActions(
            add: { viewModel.addName($0, origin: $1, to: item.id) },
            remove: { viewModel.removeName($0, from: item.id) },
            replace: { viewModel.replaceName($0, with: $1, in: item.id) },
            setIsMe: { viewModel.setIsMe($0, for: item.id) })
    }
}
