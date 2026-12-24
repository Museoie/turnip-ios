import Foundation
import os
import Photos

/// One video that produced at least one saved clip (`docs/PROFILE_DESIGN.md` §2.1).
struct LibrarySource: Codable, Hashable, Sendable {
    /// The original's `PHAsset.localIdentifier` on this device. Never leaves the device. A library
    /// restored onto another device holds the old device's, which `cloudID` relinks.
    var assetID: String
    /// The original's `PHCloudIdentifier`, which names it on every device sharing the user's iCloud
    /// Photos library. `nil` until Photos has one for it, and for records written before the
    /// library kept it. Never leaves the device.
    var cloudID: String?
    /// The `DeviceMark` of the device that first saved a clip of it; `nil` for records written
    /// before the library stamped them, and where the Keychain couldn't be read.
    var savedOn: String?
    /// When the original was recorded (`PHAsset.creationDate`); `nil` when Photos had no date.
    var recordedAt: Date?
    var duration: TimeInterval
}

/// One clip saved to Photos (`docs/PROFILE_DESIGN.md` §2.1).
struct LibraryClip: Codable, Hashable, Identifiable, Sendable {
    /// The clip's `clip_id`, minted when the clip was created on Name Clips: the ID a contribution
    /// sends.
    let id: UUID
    var sourceAssetID: String
    /// The window, in source seconds.
    var startTime: TimeInterval
    var endTime: TimeInterval
    /// The saved clip's `PHAsset.localIdentifier` on this device. Never leaves the device. A library
    /// restored onto another device holds the old device's, which `exportCloudID` relinks.
    var exportAssetID: String
    /// The saved clip's `PHCloudIdentifier`, as `LibrarySource.cloudID`. Never leaves the device.
    var exportCloudID: String?
    /// The `DeviceMark` of the device that saved `exportAssetID`, as `LibrarySource.savedOn`.
    var savedOn: String?
    var names: [ClipName]
    var isMe: Bool
    var isAutoDetected: Bool
    /// How the trick model proposed the clip; `nil` for a clip the heuristic proposed or the user
    /// added, and for every clip saved before the app had a trick model.
    var proposal: ModelProposal?
    /// The stored pose this clip was cut from (`SourcePoseStore`). A clip names its own, rather
    /// than its source holding one, because following everyone gives a video a pose per person,
    /// and a person's ID only means something inside one analysis. `nil` when the save had no
    /// pose to keep, and for every clip saved before the library kept pose.
    var poseID: String?
    /// When the trick happened: the source's recording date plus the clip's offset into it, or the
    /// save's date when Photos had no recording date. Sessions and the gallery's order read it.
    var recordedAt: Date
    let savedAt: Date
    /// When a name was last given to the clip, by its save or on the Profile's screens: what orders
    /// the user's recent names (`ClipLibrary.recentNames`). `nil` for a clip saved before the
    /// library kept it, which counts from `savedAt`.
    var namedAt: Date?
    /// The trick names last confirmed held by the farm for this clip (`ContributionOutbox`), or
    /// `nil` if the clip has never been contributed. Optional so libraries saved before this field
    /// existed still decode cleanly.
    var contributedNames: [ClipName]?

    var duration: TimeInterval { endTime - startTime }
}

/// A trick-model proposal shown on Name Clips and trashed there, on a pose the library keeps
/// (`docs/PERSONALIZATION_DESIGN.md` §3): the source, the pose of the person it was proposed for,
/// and the canonical 10 Hz frames it was proposed over, end exclusive. Nothing else: not a clip,
/// an export or a name. The personal keep layer reads it as a segment the user didn't keep.
struct DismissedWindow: Codable, Hashable, Sendable {
    var sourceAssetID: String
    let poseID: String
    let startFrame: Int
    let endFrame: Int
}

/// What one save, Clip List's or Name Clips', hands the library: the video and each of its clips now in Photos.
struct LibrarySave: Sendable {
    struct Clip: Sendable {
        let id: UUID
        let window: TrickWindow
        let exportAssetID: String
        let names: [ClipName]
        let isMe: Bool
        let isAutoDetected: Bool
        let proposal: ModelProposal?
        var poseID: String?
        /// The clip's embedding under the model that analyzed it. For the personal layer, whose
        /// cache keeps it; the library doesn't, since it would go into device backups.
        var embedding: ClipEmbedding?
    }

    let sourceAssetID: String
    let sourceDuration: TimeInterval
    let clips: [Clip]
    /// The proposals trashed on the video, each on a pose this save stores. Empty while Settings'
    /// Learn from my clips is off.
    var dismissedWindows: [DismissedWindow] = []
    /// The trick model's run over each stored pose, by pose ID, for the personal layer's cache;
    /// the library doesn't keep it, for the same reason as `Clip.embedding`.
    var runs: [String: WindowEmbeddings] = [:]
    /// When the source was recorded, for a draft's take, whose original Photos may not have
    /// (`Draft.recordedAt`); a video in Photos is dated by Photos.
    var sourceRecordedAt: Date?
}

/// The on-device clip library (`docs/PROFILE_DESIGN.md` §2): every clip Clip List or Name Clips saved, its
/// names and whether it shows the user, and the achievements earned from them. The Profile is
/// computed from it on the device. All that ever leaves is what a contribution sends: a saved
/// clip's id and names, read here so a waiting upload sends the clip as it stands.
///
/// Records point at their videos by `PHAsset.localIdentifier`, which is minted per device, and keep
/// each video's iCloud identifier beside it, so a library restored onto a new device finds its
/// videos again (`relinkAssets`).
///
/// Kept as one JSON file in `Application Support/`, which is in the user's device backups and is
/// never evicted, rewritten whole and atomically on every change. The file carries a schema
/// version: a file this build can't read — corrupt, or written by a newer build — is moved aside
/// under a dated name rather than overwritten, and the library starts empty. A failed write is
/// logged and leaves the change in memory for this run; the next change writes the whole library
/// again.
@MainActor
final class ClipLibrary: ObservableObject {
    static let shared = ClipLibrary(
        fileURL: ClipLibrary.defaultFileURL, vocabulary: { VocabularyStore.shared.current },
        deviceMark: { DeviceMark.current() })

    static let schemaVersion = 1

    @Published private(set) var clips: [LibraryClip] = [] {
        didSet { recentNamesByTime = nil }
    }
    @Published private(set) var sources: [LibrarySource] = []
    @Published private(set) var earned: [EarnedAchievement] = []
    /// Trashed proposals on the poses the library keeps, for the personal layer. Each goes with
    /// its pose, and all of them when Learn from my clips is turned off.
    @Published private(set) var dismissedWindows: [DismissedWindow] = []
    /// Whether a relink pass is under way, so the Profile appearing again doesn't start another.
    private var isRelinking = false
    /// When the Profile last started a relink pass (`relinkAssetsIfDue`).
    private var lastRelinkStart: Date?
    /// The least time between two relink passes the Profile starts: each one asks Photos about
    /// every record still without a video or an iCloud identifier.
    static let relinkInterval: TimeInterval = 5 * 60
    /// Which device decided whether the records saved before the library stamped them were saved
    /// there, and what it decided (`LibraryDevice.legacySavedHere`).
    private var legacyOrigin: LegacyOrigin?
    /// Every name on a clip, each spelling once, the most recently given first: `recentNames`
    /// before it groups by trick, worked out again only once the clips change.
    private var recentNamesByTime: [String]?

    private let fileURL: URL?
    let poseStore: SourcePoseStore
    private let vocabulary: @MainActor () -> TrickVocabulary
    private let calendar: Calendar
    private let now: () -> Date
    /// Speaks an achievement earned by a name given on the Profile's own screens. One earned by a
    /// save on Clip List or Name Clips is spoken by that save's own announcement instead.
    private let announce: AccessibilityAnnouncing
    /// This device's `DeviceMark`, read when it's needed.
    private let deviceMark: () -> String?
    private static let logger = Logger(subsystem: "com.hoiekim.turnip", category: "ClipLibrary")

    private struct Snapshot: Codable {
        var schemaVersion: Int
        var sources: [LibrarySource]
        var clips: [LibraryClip]
        var earned: [EarnedAchievement]
        /// Optional so a file written before the library kept them still reads.
        var dismissedWindows: [DismissedWindow]?
        var legacyOrigin: LegacyOrigin?
    }

    private struct LegacyOrigin: Codable, Equatable {
        let deviceMark: String
        let savedHere: Bool
    }

    private struct SchemaHeader: Decodable {
        let schemaVersion: Int
    }

    init(
        fileURL: URL?,
        vocabulary: @escaping @MainActor () -> TrickVocabulary,
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping () -> Date = Date.init,
        announce: @escaping AccessibilityAnnouncing = postAccessibilityAnnouncement,
        deviceMark: @escaping () -> String? = { nil }
    ) {
        self.fileURL = fileURL
        self.poseStore = SourcePoseStore(besideLibraryFile: fileURL)
        self.vocabulary = vocabulary
        self.calendar = calendar
        self.now = now
        self.announce = announce
        self.deviceMark = deviceMark
        load()
    }

    nonisolated static var defaultFileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ClipLibrary", isDirectory: true)
            .appendingPathComponent("library.json")
    }

    // MARK: - Reading

    func clip(_ id: UUID) -> LibraryClip? {
        clips.first { $0.id == id }
    }

    /// Saved clips with no name yet, for "Needs a name": the most recent video first, each video's
    /// clips in the order they happen.
    var unnamedClips: [LibraryClip] {
        clips.filter(\.names.isEmpty).sorted { lhs, rhs in
            let lhsSource = lhs.recordedAt.addingTimeInterval(-lhs.startTime)
            let rhsSource = rhs.recordedAt.addingTimeInterval(-rhs.startTime)
            if lhs.sourceAssetID != rhs.sourceAssetID { return lhsSource > rhsSource }
            return lhs.startTime < rhs.startTime
        }
    }

    /// The names given to clips of `clip`'s video, each once, in the order the clips happen: the
    /// first suggestions when naming it, since a session is mostly repeats of a few tricks.
    func namesUsed(alongside clip: LibraryClip) -> [String] {
        var seen = Set<String>()
        return clips
            .filter { $0.sourceAssetID == clip.sourceAssetID }
            .sorted { $0.startTime < $1.startTime }
            .flatMap(\.names)
            .map(\.name)
            .filter { seen.insert(TrickVocabulary.normalized($0)).inserted }
    }

    /// The names the user has given saved clips, the most recently given first, one per trick: the
    /// naming suggestions offer them after the names on the clip's own video, so a name used on an
    /// earlier video is a tap away (`docs/PROFILE_DESIGN.md` §4.2). A name resolves to its trick as
    /// the gallery groups it, under today's vocabulary, so `cork` and `corkscrew` take one place,
    /// spelled as it was given last. A combo stays one name. Only names still on a clip count, so a
    /// name removed from every clip drops out.
    var recentNames: [String] {
        let vocabulary = self.vocabulary()
        var seen = Set<String>()
        return namesByTime.filter { name in
            let key = vocabulary.canonicalName(for: name).map(TrickVocabulary.normalized)
                ?? TrickVocabulary.normalized(name)
            return seen.insert(key).inserted
        }
    }

    private var namesByTime: [String] {
        if let recentNamesByTime { return recentNamesByTime }
        var seen = Set<String>()
        let names = clips
            .sorted { lhs, rhs in
                let lhsAt = lhs.namedAt ?? lhs.savedAt, rhsAt = rhs.namedAt ?? rhs.savedAt
                return lhsAt != rhsAt ? lhsAt > rhsAt : lhs.id.uuidString < rhs.id.uuidString
            }
            // A clip's later names were given after its earlier ones.
            .flatMap { $0.names.reversed() }
            .map(\.name)
            .filter { seen.insert(TrickVocabulary.normalized($0)).inserted }
        recentNamesByTime = names
        return names
    }

    // MARK: - Writing

    /// Records a save: the video, and each clip with the asset Photos gave it and the names it had.
    /// A clip already in the library is updated in place, keeping the date it was first saved —
    /// a retry after a partial failure, or a clip edited and saved again. Returns the achievements
    /// the save earned, for the save's own announcement to speak.
    @discardableResult
    func record(_ save: LibrarySave, sourceRecordedAt: Date?) -> [EarnedAchievement] {
        guard !save.clips.isEmpty else { return [] }
        let savedAt = now()
        let mark = deviceMark()
        let source: LibrarySource
        if let index = sources.firstIndex(where: { $0.assetID == save.sourceAssetID }) {
            sources[index].recordedAt = sources[index].recordedAt ?? sourceRecordedAt
            sources[index].duration = save.sourceDuration
            source = sources[index]
        } else {
            source = LibrarySource(
                assetID: save.sourceAssetID, savedOn: mark, recordedAt: sourceRecordedAt,
                duration: save.sourceDuration)
            sources.append(source)
        }
        for saved in save.clips {
            let existing = clip(saved.id)
            let clip = LibraryClip(
                id: saved.id,
                sourceAssetID: save.sourceAssetID,
                startTime: saved.window.startTime,
                endTime: saved.window.endTime,
                exportAssetID: saved.exportAssetID,
                exportCloudID: existing?.exportAssetID == saved.exportAssetID ? existing?.exportCloudID : nil,
                savedOn: existing?.exportAssetID == saved.exportAssetID ? existing?.savedOn : mark,
                names: saved.names,
                isMe: saved.isMe,
                isAutoDetected: saved.isAutoDetected,
                proposal: saved.proposal,
                poseID: saved.poseID ?? existing?.poseID,
                recordedAt: source.recordedAt?.addingTimeInterval(saved.window.startTime) ?? existing?.recordedAt
                    ?? savedAt,
                savedAt: existing?.savedAt ?? savedAt,
                // A save again with the same names gives none.
                namedAt: existing.map { $0.names == saved.names } == true ? existing?.namedAt : savedAt,
                contributedNames: existing?.contributedNames)
            if let index = clips.firstIndex(where: { $0.id == saved.id }) {
                clips[index] = clip
            } else {
                clips.append(clip)
            }
        }
        let storedPoses = Set(clips.compactMap(\.poseID))
        for window in save.dismissedWindows
        where storedPoses.contains(window.poseID) && !dismissedWindows.contains(window) {
            dismissedWindows.append(window)
        }
        let newlyEarned = recordEarned()
        persist()
        return newlyEarned
    }

    /// Adds a trick name to a saved clip, by the same rules as naming on Name Clips.
    func addName(_ name: String, origin: LabelOrigin, to id: UUID) {
        let namedAt = now()
        update(id) { clip in
            guard clip.names.addName(name, origin: origin) else { return false }
            clip.namedAt = namedAt
            return true
        }
    }

    func removeName(_ name: ClipName, from id: UUID) {
        update(id) { clip in
            let count = clip.names.count
            clip.names.removeAll { $0 == name }
            return clip.names.count != count
        }
    }

    /// "Did you mean": the vocabulary's spelling in place of a typed name.
    func replaceName(_ name: ClipName, with canonical: String, in id: UUID) {
        let namedAt = now()
        update(id) { clip in
            guard clip.names.replaceName(name, with: canonical) else { return false }
            clip.namedAt = namedAt
            return true
        }
    }

    func setIsMe(_ isMe: Bool, for id: UUID) {
        update(id) { clip in
            guard clip.isMe != isMe else { return false }
            clip.isMe = isMe
            return true
        }
    }

    /// Records the exact trick names the farm confirmed holding for each delivered clip, so
    /// post-save contribution and saved-clip backfill skip clips whose current vocabulary names
    /// are already on the farm.
    func markContributed(_ delivered: [ClipContribution]) {
        var changed = false
        for item in delivered {
            guard let index = clips.firstIndex(where: { $0.id == item.clipID }) else { continue }
            guard clips[index].contributedNames != item.names else { continue }
            clips[index].contributedNames = item.names
            changed = true
        }
        if changed { persist() }
    }

    /// Removes a clip from the library; its video in Photos is the caller's to delete or keep. A
    /// video with no clip left goes too, and so does a pose no clip names any more, with the
    /// trashed proposals on it. What the clip earned stays earned.
    func delete(_ id: UUID) {
        delete([id])
    }

    /// Removes several clips at once, each as `delete(_:)` removes one, in one write. IDs no clip
    /// has are skipped.
    func delete(_ ids: Set<UUID>) {
        let removed = clips.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return }
        clips.removeAll { ids.contains($0.id) }
        let releasedSources = Set(removed.map(\.sourceAssetID)).subtracting(clips.map(\.sourceAssetID))
        sources.removeAll { releasedSources.contains($0.assetID) }
        let releasedPoses = Set(removed.compactMap(\.poseID)).subtracting(clips.compactMap(\.poseID))
        dismissedWindows.removeAll { releasedPoses.contains($0.poseID) }
        persist()
        for poseID in releasedPoses {
            poseStore.remove(poseID)
        }
    }

    /// `relinkAssets` against Photos, as the Profile runs it whenever it appears and whenever the
    /// app becomes active: at most once per `relinkInterval`, since it asks Photos about every
    /// record still without a video or an iCloud identifier.
    func relinkAssetsIfDue(using lookup: LibraryAssetLookup = .photos) async {
        if let lastRelinkStart, now().timeIntervalSince(lastRelinkStart) < Self.relinkInterval { return }
        lastRelinkStart = now()
        await relinkAssets(using: lookup)
    }

    /// Points every record at its video on this device, and keeps each video's iCloud identifier
    /// (`LibraryAssetRelink`): a library restored onto a new device finds its videos as iCloud
    /// Photos brings them down, and one still on the device that saved it gathers the iCloud
    /// identifiers a later restore needs. The lookups run off the main actor; a record changed
    /// meanwhile keeps its change.
    func relinkAssets(using lookup: LibraryAssetLookup = .photos) async {
        guard !isRelinking, !clips.isEmpty || !sources.isEmpty else { return }
        isRelinking = true
        defer { isRelinking = false }
        let clips = self.clips
        let sources = self.sources
        let device = deviceMark().map { mark in
            LibraryDevice(mark: mark, legacySavedHere: legacyOrigin?.deviceMark == mark ? legacyOrigin?.savedHere : nil)
        }
        let relink = await Task.detached(priority: .utility) {
            LibraryAssetRelink.make(clips: clips, sources: sources, device: device, lookup: lookup)
        }.value
        guard !relink.isEmpty else { return }
        var changed = false
        if let device, let savedHere = relink.legacySavedHere, legacyOrigin?.deviceMark != device.mark {
            legacyOrigin = LegacyOrigin(deviceMark: device.mark, savedHere: savedHere)
            changed = true
        }
        changed = apply(relink) || changed
        if changed { persist() }
    }

    /// Applies a pass where each record still holds what the pass read; returns whether anything
    /// changed.
    private func apply(_ relink: LibraryAssetRelink) -> Bool {
        var changed = false
        for (id, change) in relink.exports {
            guard let index = clips.firstIndex(where: { $0.id == id }), clips[index].exportAssetID == change.before
            else { continue }
            clips[index].exportAssetID = change.after
            changed = true
        }
        changed = applyCloudIDs(relink) || changed
        for (heldID, localID) in relink.sources {
            changed = moveSource(heldID, to: localID) || changed
        }
        return changed
    }

    private func applyCloudIDs(_ relink: LibraryAssetRelink) -> Bool {
        var changed = false
        for (id, change) in relink.exportCloudIDs {
            guard let index = clips.firstIndex(where: { $0.id == id }), clips[index].exportAssetID == change.before,
                clips[index].exportCloudID == nil else { continue }
            clips[index].exportCloudID = change.after
            changed = true
        }
        for (heldID, cloudID) in relink.sourceCloudIDs {
            guard let index = sources.firstIndex(where: { $0.assetID == heldID }), sources[index].cloudID == nil
            else { continue }
            sources[index].cloudID = cloudID
            changed = true
        }
        return changed
    }

    /// Moves a source, its clips and the proposals trashed on it to the identifier its video has on
    /// this device. A save of the same video made here meanwhile already has a record under that
    /// identifier: the two become one.
    private func moveSource(_ heldID: String, to localID: String) -> Bool {
        guard let index = sources.firstIndex(where: { $0.assetID == heldID }) else { return false }
        if let existing = sources.firstIndex(where: { $0.assetID == localID }) {
            sources[existing].recordedAt = sources[existing].recordedAt ?? sources[index].recordedAt
            sources[existing].cloudID = sources[existing].cloudID ?? sources[index].cloudID
            sources[existing].savedOn = sources[existing].savedOn ?? sources[index].savedOn
            sources.remove(at: index)
        } else {
            sources[index].assetID = localID
        }
        for index in clips.indices where clips[index].sourceAssetID == heldID {
            clips[index].sourceAssetID = localID
        }
        for index in dismissedWindows.indices where dismissedWindows[index].sourceAssetID == heldID {
            dismissedWindows[index].sourceAssetID = localID
        }
        var seen = Set<DismissedWindow>()
        dismissedWindows = dismissedWindows.filter { seen.insert($0).inserted }
        return true
    }

    /// Forgets every trashed proposal: Learn from my clips turned off
    /// (`docs/PERSONALIZATION_DESIGN.md` §8).
    func removeDismissedWindows() {
        guard !dismissedWindows.isEmpty else { return }
        dismissedWindows = []
        persist()
    }

    /// Records and announces what the library earns under today's vocabulary: a newer one can merge
    /// two names' counts without the library changing, so the Profile calls this as it appears and
    /// when the vocabulary changes.
    func refreshEarned() {
        let newlyEarned = recordEarned()
        guard !newlyEarned.isEmpty else { return }
        persist()
        announce(ProfileAccessibility.earnedAnnouncement(newlyEarned))
    }

    /// Writes an earned record for each level and milestone the library now reaches that none
    /// records yet.
    private func recordEarned() -> [EarnedAchievement] {
        let counts = Achievements.counts(of: clips, vocabulary: vocabulary(), calendar: calendar)
        let newlyEarned = Achievements.newlyEarned(
            counts: counts, earned: earned, vocabulary: vocabulary(), at: now())
        guard !newlyEarned.isEmpty else { return [] }
        earned += newlyEarned
        return newlyEarned
    }

    /// Applies `change` to one clip; `change` returns whether it changed anything. A change that
    /// earns something is announced here, since the screens that name saved clips have no save of
    /// their own to announce it with.
    private func update(_ id: UUID, _ change: (inout LibraryClip) -> Bool) {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return }
        var clip = clips[index]
        guard change(&clip) else { return }
        clips[index] = clip
        let newlyEarned = recordEarned()
        persist()
        if !newlyEarned.isEmpty {
            announce(ProfileAccessibility.earnedAnnouncement(newlyEarned))
        }
    }

    // MARK: - Persistence

    private func load() {
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            let header = try JSONDecoder().decode(SchemaHeader.self, from: data)
            guard header.schemaVersion == Self.schemaVersion else {
                Self.logger.error("Library schema \(header.schemaVersion) is not \(Self.schemaVersion)")
                setAside(fileURL)
                return
            }
            let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
            sources = snapshot.sources
            clips = snapshot.clips
            earned = snapshot.earned
            dismissedWindows = snapshot.dismissedWindows ?? []
            legacyOrigin = snapshot.legacyOrigin
        } catch {
            Self.logger.error("Library unreadable: \(error.localizedDescription, privacy: .public)")
            setAside(fileURL)
        }
    }

    /// Moves an unreadable library file out of the way, so the next write can't destroy what a
    /// newer build, or a later fix, could still read.
    private func setAside(_ fileURL: URL) {
        let stamp = ISO8601DateFormatter().string(from: now()).replacingOccurrences(of: ":", with: "-")
        let destination = fileURL.deletingLastPathComponent()
            .appendingPathComponent("library-unreadable-\(stamp).json")
        do {
            try FileManager.default.moveItem(at: fileURL, to: destination)
        } catch {
            Self.logger.error("Couldn't set the library aside: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func persist() {
        guard let fileURL else { return }
        let snapshot = Snapshot(
            schemaVersion: Self.schemaVersion, sources: sources, clips: clips, earned: earned,
            dismissedWindows: dismissedWindows, legacyOrigin: legacyOrigin)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(snapshot)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            Self.logger.error("Library write failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// The production pose writer for `ClipListViewModel`: lays the frames on their grid and writes
/// them off the main actor, since a long take is megabytes to compress.
func storeSourcePose(_ frames: [PoseFrameResult], duration: TimeInterval) async -> String? {
    await Task.detached(priority: .utility) {
        ContributionPose(frames: frames, duration: duration).flatMap {
            SourcePoseStore(besideLibraryFile: ClipLibrary.defaultFileURL).store($0)
        }
    }.value
}

/// The production library writer for `ClipListViewModel`: reads the video's recording date from
/// Photos, or from the save for a draft's take that went unkept.
@MainActor
func recordInClipLibrary(_ save: LibrarySave) -> [EarnedAchievement] {
    let recordedAt = PHAsset.fetchAssets(withLocalIdentifiers: [save.sourceAssetID], options: nil)
        .firstObject?.creationDate ?? save.sourceRecordedAt
    let earned = ClipLibrary.shared.record(save, sourceRecordedAt: recordedAt)
    PersonalLayer.shared.record(save)
    return earned
}
