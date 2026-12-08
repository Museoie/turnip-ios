import AVFoundation
import Foundation
import os

/// Every draft on the device (`Draft`, `docs/UIUX.md` § "Drafts"), each in a folder of its own under
/// `Application Support/Drafts/`, out of device backups (`docs/PRIVACY.md`): the take as
/// `take.mov`, the draft's state as `draft.json`, the analysis its clips were cut from as
/// `analysis.json`, and the pose scored of the take in a pose archive of its own (`Pose/`), which
/// Processing reads and adds to as it does the shared one for a video in Photos.
///
/// A draft is kept for a day after it was recorded (`Draft.lifetime`), and goes when it is finished
/// or deleted. Nothing runs in the background, so an expired draft goes the next time the app
/// starts or comes to the foreground; one open on screen waits until its screen closes.
@MainActor
final class DraftStore: ObservableObject {
    static let shared = DraftStore(directory: FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("Drafts", isDirectory: true))

    /// The drafts Home's Drafts row shows, the most recently recorded first: none expired, finished
    /// or deleted.
    @Published private(set) var drafts: [Draft] = []

    /// `nil` when the app has no `Application Support/`: then no draft can be made, and a take
    /// goes to Photos as it stops.
    private let directory: URL?
    private let now: () -> Date
    /// Every draft read or written, finished ones included until they go.
    private var all: [UUID: Draft] = [:]
    /// The drafts open on Home's cover, which expiry passes over until they close.
    private var openIDs: Set<UUID> = []
    private var publishIsScheduled = false
    /// Each draft's latest write off the main actor (its analysis, or what the camera scored live),
    /// which waits for the one before it. A read of either waits for it, and a removed draft's
    /// folder goes only after it, so no write lands in a folder already gone.
    private var writes: [UUID: Task<Void, Never>] = [:]

    private nonisolated static let logger = Logger(subsystem: "com.hoiekim.turnip", category: "DraftStore")

    init(directory: URL?, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.now = now
        load()
    }

    // MARK: - Reading

    func draft(_ id: UUID) -> Draft? {
        all[id]
    }

    /// The take's file.
    func videoURL(for id: UUID) -> URL? {
        folder(for: id)?.appendingPathComponent("take.mov")
    }

    /// The pose archive of the draft's own, in its folder: Processing reads what the camera scored
    /// live from it and keeps what an analysis scores in it, and it goes with the draft.
    func poseArchive(for id: UUID) -> VideoPoseArchive {
        VideoPoseArchive(directory: folder(for: id)?.appendingPathComponent("Pose", isDirectory: true))
    }

    /// The analysis the draft's clips were cut from, read off the main actor once any write of it
    /// still going has landed; `nil` when none was kept or it can't be read.
    func analysis(for id: UUID) async -> DraftAnalysis? {
        guard let url = folder(for: id)?.appendingPathComponent("analysis.json") else { return nil }
        await writesLanded(for: id)
        return await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(DraftAnalysis.self, from: data)
        }.value
    }

    // MARK: - Writing

    /// Makes a draft of a take that just stopped recording, moving its file in from wherever the
    /// camera wrote it. The move and a first write of the draft happen together, with nothing to
    /// wait on between them, so from the moment the take leaves where the camera wrote it a kill
    /// leaves it on Home's Drafts row. Its length is read after, and the draft written again.
    func create(movingTakeAt source: URL) async throws -> Draft {
        guard let directory else { throw DraftStoreError.noStorage }
        let stoppedAt = now()
        var draft = Draft(id: UUID(), recordedAt: stoppedAt, duration: 0)
        let fileManager = FileManager.default
        let folder = directory.appendingPathComponent(draft.id.uuidString, isDirectory: true)
        let take = folder.appendingPathComponent("take.mov")
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        Self.excludeFromBackup(directory)
        do {
            try fileManager.moveItem(at: source, to: take)
        } catch {
            try? fileManager.removeItem(at: folder)
            throw error
        }
        do {
            try write(draft)
        } catch {
            // The take goes back where it was, for the caller to save to Photos instead. Should it
            // not move, it stays in the folder rather than going with it.
            if (try? fileManager.moveItem(at: take, to: source)) != nil {
                try? fileManager.removeItem(at: folder)
            }
            throw error
        }
        all[draft.id] = draft
        let seconds = (try? await AVURLAsset(url: take).load(.duration).seconds) ?? 0
        if seconds.isFinite, seconds > 0, all[draft.id] != nil {
            draft = Draft(id: draft.id, recordedAt: stoppedAt.addingTimeInterval(-seconds), duration: seconds)
            all[draft.id] = draft
            try? write(draft)
        }
        publish()
        return draft
    }

    /// Keeps `analysis` with the draft, written off the main actor: a long take's pose is
    /// megabytes. Best effort: a draft whose analysis is lost reopens on Processing, as one never
    /// analyzed does, where "Clip it" brings back its clips.
    func saveAnalysis(_ analysis: DraftAnalysis, for id: UUID) {
        guard all[id] != nil, let url = folder(for: id)?.appendingPathComponent("analysis.json") else { return }
        enqueueWrite(for: id) {
            do {
                try JSONEncoder().encode(analysis).write(to: url, options: .atomic)
            } catch {
                Self.logger.error("Keeping a draft's analysis failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Keeps what the camera scored live of the take in the draft's pose archive, off the main
    /// actor, as the shared archive keeps it for a take in Photos: analyzing the draft reuses it.
    func keepLivePose(_ pose: PartialPoseFrames, for draft: Draft) {
        guard all[draft.id] != nil, let url = videoURL(for: draft.id) else { return }
        let archive = poseArchive(for: draft.id)
        let identifier = draft.assetIdentifier
        enqueueWrite(for: draft.id) {
            if let fingerprint = await VideoPoseArchive.Fingerprint.of(AVURLAsset(url: url)) {
                archive.keep(pose, for: identifier, fingerprint: fingerprint)
            }
        }
    }

    /// Copies the pose kept with the draft into the shared archive under the Photos identifier its
    /// take landed as, so analyzing the video from the gallery later reuses it. Waits for the
    /// draft's own pose to be kept first.
    func archivePose(of id: UUID, asSavedVideo assetIdentifier: String, in shared: VideoPoseArchive = .shared) async {
        await writesLanded(for: id)
        guard let draft = all[id], let url = videoURL(for: id) else { return }
        let archive = poseArchive(for: id)
        let draftIdentifier = draft.assetIdentifier
        await Task.detached(priority: .utility) {
            guard let fingerprint = await VideoPoseArchive.Fingerprint.of(AVURLAsset(url: url)),
                  let pose = archive.pose(for: draftIdentifier, fingerprint: fingerprint)
            else { return }
            shared.keep(pose, for: assetIdentifier, fingerprint: fingerprint)
            pose.store.discard()
        }.value
    }

    /// Changes the draft and writes it at once: a kill a moment later keeps the change. A draft
    /// already gone is left gone. The Drafts row hears of it a moment later
    /// (`schedulePublish()`): a clip list writes its draft as SwiftUI makes the list.
    func update(_ id: UUID, _ change: (inout Draft) -> Void) {
        guard var draft = all[id] else { return }
        change(&draft)
        guard draft != all[id] else { return }
        all[id] = draft
        do {
            try write(draft)
        } catch {
            Self.logger.error("Writing a draft failed: \(error.localizedDescription, privacy: .public)")
        }
        schedulePublish()
    }

    /// Marks the draft done with — saved, or deleted by the user — so it leaves the Drafts row at
    /// once and its files go when its screen closes (`close(_:)`), or now when none is open on it.
    func finish(_ id: UUID) {
        update(id) { $0.isFinished = true }
        if openIDs.contains(id) {
            publish()
        } else {
            remove(id)
        }
    }

    /// The draft is on screen: expiry waits for it.
    func open(_ id: UUID) {
        openIDs.insert(id)
    }

    /// The draft's screen has closed: a finished draft goes now, and one past its day too.
    func close(_ id: UUID) {
        openIDs.remove(id)
        guard let draft = all[id] else { return }
        if draft.isFinished || draft.expiresAt <= now() {
            remove(id)
        }
    }

    /// Deletes every draft past its day or finished, except those open on screen. At launch, and
    /// whenever the app comes to the foreground.
    func purgeExpired() {
        let date = now()
        for draft in all.values where !openIDs.contains(draft.id) && (draft.isFinished || draft.expiresAt <= date) {
            remove(draft.id)
        }
        publish()
    }

    // MARK: - Files

    private func load() {
        guard let directory,
              let folders = try? FileManager.default.contentsOfDirectory(
                  at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return }
        let decoder = JSONDecoder()
        for folder in folders {
            guard let id = UUID(uuidString: folder.lastPathComponent) else { continue }
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("draft.json")),
                  let draft = try? decoder.decode(Draft.self, from: data),
                  draft.id == id,
                  FileManager.default.fileExists(atPath: folder.appendingPathComponent("take.mov").path)
            else {
                // A folder a kill left before its draft was written, or one with no take left.
                try? FileManager.default.removeItem(at: folder)
                continue
            }
            all[id] = draft
        }
        purgeExpired()
    }

    private func folder(for id: UUID) -> URL? {
        directory?.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func write(_ draft: Draft) throws {
        guard let url = folder(for: draft.id)?.appendingPathComponent("draft.json") else {
            throw DraftStoreError.noStorage
        }
        try JSONEncoder().encode(draft).write(to: url, options: .atomic)
    }

    private func remove(_ id: UUID) {
        all[id] = nil
        if let folder = folder(for: id) {
            if let pending = writes.removeValue(forKey: id) {
                Task.detached(priority: .utility) {
                    await pending.value
                    try? FileManager.default.removeItem(at: folder)
                }
            } else {
                try? FileManager.default.removeItem(at: folder)
            }
        }
        publish()
    }

    /// Runs `work` off the main actor after the draft's write before it.
    private func enqueueWrite(for id: UUID, _ work: @escaping @Sendable () async -> Void) {
        let previous = writes[id]
        writes[id] = Task.detached(priority: .utility) {
            await previous?.value
            await work()
        }
    }

    /// Returns once every write of the draft started so far has landed.
    private func writesLanded(for id: UUID) async {
        while let pending = writes[id] {
            await pending.value
            if writes[id] == pending {
                writes[id] = nil
            }
        }
    }

    /// Publishes on the main actor's next turn, once however many changes come before it.
    private func schedulePublish() {
        guard !publishIsScheduled else { return }
        publishIsScheduled = true
        Task { @MainActor [weak self] in
            self?.publishIsScheduled = false
            self?.publish()
        }
    }

    private func publish() {
        let date = now()
        let shown = all.values
            .filter { !$0.isFinished && $0.expiresAt > date }
            .sorted { $0.recordedAt > $1.recordedAt }
        if shown != drafts {
            drafts = shown
        }
    }

    private static func excludeFromBackup(_ directory: URL) {
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}

enum DraftStoreError: LocalizedError {
    /// The app has no `Application Support/` to keep a draft in.
    case noStorage

    var errorDescription: String? {
        switch self {
        case .noStorage: return String(localized: "Turnip couldn't keep the take as a draft.")
        }
    }
}
