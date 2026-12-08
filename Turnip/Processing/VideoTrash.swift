import Foundation

/// What Processing's trash (`docs/UIUX.md` § "Processing") takes to delete the video on screen,
/// and where the screen goes once it is gone. Processing never sees the library's own asset type,
/// as with `BrowseNeighbor`: whoever pushes the screen supplies both.
struct VideoTrash {
    /// Whether the screen asks before deleting: true for a draft, which nothing outside the app
    /// asks about. A video in Photos needs no question of the app's own, since Photos asks before
    /// it deletes.
    let asksFirst: Bool
    /// Deletes the video and says what became of it.
    let delete: @MainActor () async -> VideoTrashOutcome
}

/// What a tap on Processing's trash came to.
enum VideoTrashOutcome {
    /// Nothing was deleted: the user declined Photos' confirmation.
    case kept
    /// The video couldn't be deleted, for this reason.
    case failed(String)
    /// The video is gone and the one beside it in `direction` takes its place: `browse` lands on
    /// it once the page has slid aside, as a committed swipe's browse does.
    case slide(BrowseSwipe.Direction, browse: @MainActor () -> Bool)
    /// The video is gone with no video beside it to show: the screen leaves.
    case close
}
