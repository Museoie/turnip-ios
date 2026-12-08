import Foundation

/// A camera take that isn't in Photos (`docs/UIUX.md` § "Drafts"). It is written into the app's
/// own storage the moment recording stops, and stays there with the clips cut from it so far
/// until Save Clips saves them, the user deletes it, or a day after it was recorded. Save Clips
/// saves the clips to Photos, and the take itself only when the clip list's Original tile is set to
/// Keep.
struct Draft: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    /// When the take was recorded: what the draft's day runs from, its clips' recording date in
    /// the Profile, and a kept original's creation date in Photos.
    let recordedAt: Date
    let duration: TimeInterval
    /// The Original tile's choice: whether Save Clips saves the take itself to Photos too. Off
    /// until the user keeps it.
    var keepsOriginal = false
    /// The Photos identifier the take landed as, once a Save Clips with Keep on wrote it.
    var originalAssetID: String?
    /// The clip library's source for the take's clips, set once a Save Clips wrote the original or
    /// a clip: the kept original's Photos identifier, or `assetIdentifier` when the original went
    /// unkept. From then on Keep/Discard holds, so every clip of the take names the same source.
    var sourceAssetID: String?
    /// The clips as the clip list last left them, the original not among them; `nil` while the
    /// take hasn't reached the clip list.
    var clips: [ClipListItem]?
    /// The Photos identifier each clip saved so far landed as, by item id: a save cut short, even
    /// by the app being killed, records these in the library on the next try rather than writing
    /// the clips to Photos again.
    var exportAssetIDs: [UUID: String] = [:]
    /// Set once Save Clips has saved everything it was asked to, or the draft was deleted: the
    /// draft goes once its screen closes, or at the next launch when the app is killed first.
    var isFinished = false

    /// How long a draft is kept after it was recorded.
    static let lifetime: TimeInterval = 24 * 60 * 60

    var expiresAt: Date { recordedAt.addingTimeInterval(Self.lifetime) }

    /// What stands for the take where a video already in Photos has its `PHAsset.localIdentifier`:
    /// on Home's screens, in the draft's own pose archive, and in the library and the contribution
    /// for clips of an original that went unkept. Never a Photos identifier, which has no such
    /// prefix.
    var assetIdentifier: String { Self.assetIdentifierPrefix + id.uuidString }

    static let assetIdentifierPrefix = "turnip-draft:"
}

/// What a draft keeps of the analysis its clips were cut from (`DetectedClips`, without the clips,
/// which the draft keeps as the clip list left them): the pose Auto follow fits a crop to, the
/// people a clip can belong to, and the trick model's embeddings the personal layer reads at save.
/// None is kept for a take that went to the clip list unanalyzed, by "Clip it": it reopens on
/// Processing, where the analysis can still run.
struct DraftAnalysis: Codable, Sendable {
    var poseFrames: [PoseFrameResult] = []
    var people: [PoseTrack] = []
    var windowEmbeddings: [WindowEmbeddings] = []

    init(poseFrames: [PoseFrameResult] = [], people: [PoseTrack] = [], windowEmbeddings: [WindowEmbeddings] = []) {
        self.poseFrames = poseFrames
        self.people = people
        self.windowEmbeddings = windowEmbeddings
    }

    init(_ detection: DetectedClips) {
        self.init(
            poseFrames: detection.poseFrames, people: detection.people, windowEmbeddings: detection.windowEmbeddings)
    }

    /// The analysis as a reopened draft's clip list takes it: its clips are the draft's own.
    var detection: DetectedClips {
        DetectedClips(clips: [], poseFrames: poseFrames, people: people, windowEmbeddings: windowEmbeddings)
    }
}
