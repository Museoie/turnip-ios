import Foundation
import os

/// Loads the trick model the OTA update staged, once per launch, for every analysis to share.
///
/// Once, so a session never switches models partway: an update staged after the load waits for
/// the next launch, and the loaded model is kept, never reloaded from the store, whose files
/// the next update may replace.
///
/// A model staged since the last load is tried first. If it loads, the store makes it the active
/// model and lets the one before it go; if it doesn't, the store deletes it and the active model,
/// kept for exactly this, loads instead (`MODEL_CONTRACT.md` §4). `model()` returns `nil` when
/// nothing is staged or nothing staged loads. Analysis then proposes clips with the heuristic
/// `TrickWindowDetector`, so the app is never without a proposal path.
actor TrickModelLoader {
    static let shared = TrickModelLoader(store: ModelUpdateStore.production)

    private static let logger = Logger(subsystem: "com.hoiekim.turnip", category: "TrickModel")
    private let store: ModelUpdateStore?
    private let poseEngine: String
    private var loading: Task<TrickModel?, Never>?

    init(store: ModelUpdateStore?, poseEngine: String = PoseEngineLoader.activeEngineIdentifier) {
        self.store = store
        self.poseEngine = poseEngine
    }

    /// The loaded model, loading it on the first call; later and overlapping calls share that
    /// first load, failed or not.
    func model() async -> TrickModel? {
        if let loading { return await loading.value }
        let store = store
        let poseEngine = poseEngine
        let task = Task.detached(priority: .userInitiated) {
            await Self.load(from: store, poseEngine: poseEngine)
        }
        loading = task
        return await task.value
    }

    private static func load(from store: ModelUpdateStore?, poseEngine: String) async -> TrickModel? {
        guard let store else { return nil }
        if let pending = store.pendingModel() {
            if let model = await load(pending, poseEngine: poseEngine) {
                store.markLoaded(pending.version)
                return model
            }
            if isCompatible(pending, poseEngine: poseEngine) {
                store.discard(pending.version)
            }
        }
        guard let active = store.activeModel() else { return nil }
        return await load(active, poseEngine: poseEngine)
    }

    private static func isCompatible(_ staged: ModelUpdateStore.StagedModel, poseEngine: String) -> Bool {
        guard let manifestData = try? Data(contentsOf: staged.manifestURL),
              let manifest = try? ModelUpdateManifest(json: manifestData)
        else { return true }
        return manifest.admits(poseEngine: poseEngine)
    }

    private static func load(_ staged: ModelUpdateStore.StagedModel, poseEngine: String) async -> TrickModel? {
        let version = staged.version.rawValue
        guard isCompatible(staged, poseEngine: poseEngine) else {
            logger.notice(
                "Skipped trick model \(version, privacy: .public): incompatible with \(poseEngine, privacy: .public)")
            return nil
        }
        do {
            let model = try await TrickModel.load(artifact: staged.artifactURL, version: version)
            logger.notice("Loaded trick model \(version, privacy: .public)")
            return model
        } catch {
            let reason = String(describing: error)
            logger.error("Trick model \(version, privacy: .public) didn't load: \(reason, privacy: .public)")
            return nil
        }
    }
}
