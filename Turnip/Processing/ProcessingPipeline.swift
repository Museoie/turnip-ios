import AVFoundation
import CoreGraphics
import Foundation
import os

/// Typed failures of a processing run, surfaced by the screen's error state.
enum ProcessingError: LocalizedError {
    case assetHasNoVideoTrack

    var errorDescription: String? {
        switch self {
        case .assetHasNoVideoTrack:
            return "The selected video has no video track to analyze."
        }
    }
}

/// One progress report from a pipeline run.
struct ProcessingProgress: Sendable {
    /// 1-based count of frames run through inference so far.
    let frame: Int
    /// Estimated from the track's duration × frame rate; nil when the track reports no frame rate.
    let totalFrames: Int?
    /// The just-processed frame's position in the source video and the poses it scored
    /// there — the processing screen scrubs its preview to this timestamp and draws the
    /// skeletons over it, so the video visibly tracks the progress bar rather than sitting
    /// static and paused. One skeleton when the run follows one person, everyone's when it
    /// follows everyone. Defaulted so the pipeline's own reports are the only required
    /// call site; a caller with no frame in hand (tests, the screenshot harness) gets an
    /// inert progress report instead of a compile error.
    var timestamp: TimeInterval = 0
    var skeletons: [[PoseKeypoint]] = []

    /// 0...1 for `ProgressView`; nil when the total is unknown, in which case the view shows
    /// an indeterminate spinner next to the frame counter.
    var fraction: Double? {
        guard let totalFrames, totalFrames > 0 else { return nil }
        return min(max(Double(frame) / Double(totalFrames), 0), 1)
    }

    /// "Analyzing frame 400 of 1,200" per `docs/UIUX.md` § "Processing". The denominator is
    /// dropped when the track reports no frame rate, and also when the count has overrun it:
    /// the estimate comes from an average frame rate, which variable-frame-rate capture beats,
    /// and "frame 412 of 400" reads as a bug where a bare counter reads as an unknown length.
    /// The counts are interpolated as already-rendered strings, not as `Int`s: interpolating an
    /// integer into a `String.LocalizationValue` formats it for the current locale, which turns
    /// "1200" into "1,200" — or "1.200" elsewhere — where `docs/UIUX.md` asks for "400/1200" and
    /// `ClipDurationFormatter` makes the same call about its own separator.
    var label: String {
        guard let totalFrames, frame <= totalFrames else {
            return String(localized: "Analyzing frame \(String(frame))…")
        }
        return String(localized: "Analyzing frame \(String(frame)) of \(String(totalFrames))")
    }
}

/// One detected trick ready for triage: its time window plus the crop rect the pipeline
/// computed from the window's pose keypoints (docs/DESIGN.md steps 5-6).
///
/// This is the processing screen's output contract. It deliberately mirrors — rather than
/// reuses — `ClipListItem` (Turnip/ClipList/ClipListItem.swift): a screen's output contract
/// should not be its neighbour's view model, so the home flow maps each clip to a
/// `ClipListItem` when it wires the two.
struct ProcessedClip: Hashable, Sendable {
    let window: TrickWindow
    let cropRect: NormalizedRect
    /// Whose trick this is, a `PoseTrack.id` in `DetectedClips.people`, when the run followed
    /// everyone; `nil` when it followed one person.
    var personID: Int?
    /// How the trick model proposed the clip, with the names it starts with; `nil` when the
    /// heuristic found it.
    var proposal: ModelProposal?
    /// The canonical frames the trick model proposed, before any clamp to the video: what a
    /// trashed proposal leaves behind (`docs/PERSONALIZATION_DESIGN.md` §3). `nil` when the
    /// heuristic found it.
    var proposedFrames: Range<Int>?
    /// How sure detection is that the clip holds a trick, 0...1: the trick model's segment score
    /// (`ProposedClip.confidence`) or the heuristic's (`DetectedWindow.confidence`). What Clip
    /// List's confidence filter reads.
    var confidence: Float?
}

/// What detection yields for one video: the clips, with every sampled frame they were cut
/// from. The frames travel with the clips because the editor needs frames beyond a clip's
/// own window — Auto follow frames whatever keypoints the trimmed window holds, and a trim
/// handle dragged outward pulls in frames the clip didn't start with — and both the file
/// pipeline and the camera's live scoring are sources of them.
struct DetectedClips: Hashable, Sendable {
    /// One clip per detected trick window, in video order.
    let clips: [ProcessedClip]
    /// Every scored frame of the video, in video order, in the display-orientation
    /// normalized space the clips' crop rects were computed in: the pose of the person the
    /// model was surest of in each. What a clip without a person reads.
    let poseFrames: [PoseFrameResult]
    /// The people whose tricks became clips, when the run followed everyone. Only those: the
    /// detection rides in the navigation path and is hashed on every push.
    var people: [PoseTrack] = []
    /// The trick model's embeddings over each pose it proposed clips from: the one person's, or
    /// each of `people`'s. Empty when the heuristic proposed.
    var windowEmbeddings: [WindowEmbeddings] = []

    /// The frames a clip's crop, follow path and the editor's Auto follow read: its own person's
    /// when it has one, every scored frame otherwise.
    func poseFrames(forPerson personID: Int?) -> [PoseFrameResult] {
        personID.flatMap { id in people.first { $0.id == id }?.frames } ?? poseFrames
    }
}

/// The pipeline's terminal output: what the success destination needs.
struct ProcessingResult: Sendable {
    let detection: DetectedClips
    /// The analyzed asset, for thumbnail loading downstream.
    let asset: AVURLAsset
    /// `true` when the user went straight to the clip list from Processing's idle state
    /// without running the pipeline (`ProcessingViewModel.skipAnalysis`). The detection is
    /// then empty by construction, not by finding nothing, so the clip list must not put up
    /// its "No tricks found" notice over it — that is the one thing a consumer can't tell
    /// from an empty `detection` alone.
    var analysisSkipped = false

    var clips: [ProcessedClip] { detection.clips }
}

/// The seam between the pipeline and frame decoding, so tests can feed canned frames without
/// a video file.
protocol FrameSampling: Sendable {
    func sampleFrames(from asset: AVURLAsset, handler: @Sendable (SampledFrame) async throws -> Void) async throws
    /// One frame per wanted time — the first at or after it — rather than a whole-take sweep.
    func sampleFrames(
        from asset: AVURLAsset, at times: [TimeInterval],
        handler: @Sendable (SampledFrame) async throws -> Void
    ) async throws
}

extension VideoFrameSampler: FrameSampling {}

/// The seam the processing view model runs against: the real `ProcessingPipeline` in the app,
/// scripted fakes in tests.
protocol ProcessingRunning: Sendable {
    /// `people` is read when the user starts the run, not when the screen was built: the screen
    /// carries its own choice of mode. `onProgress` escapes: the throttled report is made from
    /// inside the sampler's handler, which outlives the call that formed the closure.
    func run(
        video: SelectedVideo,
        people: PersonMode,
        onProgress: @escaping @Sendable (ProcessingProgress) async -> Void
    ) async throws -> ProcessingResult
}

/// Runs the full detection pipeline for the processing screen: sample frames, run pose
/// inference per frame, then collapse the pose output into trick windows with crop rects
/// (docs/DESIGN.md steps 2-6).
///
/// Takes a `SelectedVideo` rather than a `PHAsset` or a bare URL: Home already resolves the
/// picked asset — including the iCloud download and the slow-motion composition export — and
/// hands over the readable `AVURLAsset`, so PhotoKit stays out of the pipeline entirely.
///
/// Progress is per processed frame — `docs/UIUX.md` § "Processing" wants "analyzing frame
/// 400/1200", not a spinner — with the total estimated from the track's duration × frame
/// rate. Cancellation is cooperative: the sampler loop checks between frames, so cancelling
/// the run's `Task` stops the run after the in-flight frame. A `CancellationError` is never
/// wrapped — the view model must see it unwrapped to distinguish cancel from failure.
struct ProcessingPipeline: Sendable {
    /// Builds the per-frame inference function once per run, so the model loads a single time
    /// rather than per frame. The default loads the bundled MoveNet MultiPose model; tests
    /// inject a stub.
    typealias InferenceFactory = @Sendable () async throws -> @Sendable (SampledFrame) async throws -> [DetectedPerson]
    /// The trick model a run proposes clips with, or `nil` for the heuristic: none is staged, or
    /// it failed to load. The default is the app's one shared loader.
    typealias TrickModelFactory = @Sendable () async -> TrickModel?
    /// The personal keep layer in use, if any (`docs/PERSONALIZATION_DESIGN.md` §4.3).
    typealias KeepLayerFactory = @Sendable () async -> PersonalKeepLayer?

    let sampler: any FrameSampling
    /// Samples per second of footage this run targets — `TurnipSettings.analysisGranularity`
    /// when a caller reads settings, `VideoFrameSampler.targetSamplesPerSecond` otherwise. Drives
    /// both the default `sampler` (when the caller doesn't supply its own) and the progress
    /// denominator in `estimatedSampledFrames`, so the two agree on one rate. Detection needs no
    /// rate: its signal is a speed and its thresholds are durations.
    let sampleRate: Int
    let makeInference: InferenceFactory
    let cropRectCalculator: CropRectCalculator
    let windowDetector: TrickWindowDetector
    let loadTrickModel: TrickModelFactory
    let loadKeepLayer: KeepLayerFactory
    let proposalRules: TrickProposalRules
    /// Where a run looks first for a pose an earlier run, or the camera, scored of the same video,
    /// and where it keeps what it scored (`VideoPoseArchive`). `nil` keeps nothing and reuses
    /// nothing: the tests, and the camera's own detection, whose take is kept once it is in Photos.
    let poseArchive: VideoPoseArchive?
    let personTracker = PersonTracker()
    private static let logger = Logger(subsystem: "com.hoiekim.turnip", category: "TrickModel")

    init(
        sampler: (any FrameSampling)? = nil,
        sampleRate: Int = VideoFrameSampler.targetSamplesPerSecond,
        makeInference: @escaping InferenceFactory = ProcessingPipeline.defaultInference,
        cropRectCalculator: CropRectCalculator = CropRectCalculator(),
        windowDetector: TrickWindowDetector? = nil,
        loadTrickModel: @escaping TrickModelFactory = { await TrickModelLoader.shared.model() },
        loadKeepLayer: @escaping KeepLayerFactory = { await PersonalLayer.shared.keepLayer },
        proposalRules: TrickProposalRules = TrickProposalRules(),
        poseArchive: VideoPoseArchive? = nil
    ) {
        self.sampler = sampler ?? VideoFrameSampler(sampleRate: sampleRate)
        self.sampleRate = sampleRate
        self.makeInference = makeInference
        self.cropRectCalculator = cropRectCalculator
        self.windowDetector = windowDetector ?? TrickWindowDetector()
        self.loadTrickModel = loadTrickModel
        self.loadKeepLayer = loadKeepLayer
        self.proposalRules = proposalRules
        self.poseArchive = poseArchive
    }

    /// Loads the active pose engine once, then answers each frame with everyone it found.
    private static let defaultInference: InferenceFactory = {
        let model = try await PoseEngineLoader.load()
        return { frame in try await model.runInference(on: frame.pixelBuffer) }
    }

    func run(
        video: SelectedVideo,
        people mode: PersonMode = .one,
        onProgress: @escaping @Sendable (ProcessingProgress) async -> Void
    ) async throws -> ProcessingResult {
        let asset = video.asset
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw ProcessingError.assetHasNoVideoTrack
        }
        // The asset's duration, loaded here so the detected windows are
        // clamped before they reach triage: without it the trailing buffer
        // lets the last window run past the file, and the card labels a
        // longer clip than the export produces. It is also what a kept pose is checked against.
        let duration = try await asset.load(.duration).seconds
        var fingerprint: VideoPoseArchive.Fingerprint?
        if poseArchive != nil {
            fingerprint = await VideoPoseArchive.Fingerprint.of(asset)
        }
        let analyzed = Analyzed(video: video, duration: duration, fingerprint: fingerprint)
        // The archive's entry before the camera's frames on the video: once the take is in Photos the
        // entry holds those frames too, and every analysis of the video since.
        let kept = fingerprint.flatMap { poseArchive?.pose(for: video.assetIdentifier, fingerprint: $0) }
        if let scored = kept ?? video.partialPose {
            return try await backfill(scored, of: analyzed, isKept: kept != nil, people: mode, onProgress: onProgress)
        }
        let totalFrames = await Self.estimatedSampledFrames(of: videoTrack, sampleRate: sampleRate)
        let interval = await Self.sampleInterval(of: videoTrack, sampleRate: sampleRate)

        let infer = try await makeInference()
        // The scored frames stream to a disk-backed store, not an array: a long take's
        // frames would otherwise sit in memory twice over — once here, once in the result.
        // The store holds 64 KB in memory; the detection pass re-reads it from disk.
        let store = PoseFrameStore()
        defer { store.discard() }
        let firstRenderSize = FirstRenderSize()
        let reportClock = ProgressReportClock()
        do {
            try await sampler.sampleFrames(from: asset) { frame in
                let scored = MultiPoseFrame(
                    frameIndex: frame.frameIndex, timestamp: frame.timestamp, people: try await infer(frame))
                try store.append(scored)
                await firstRenderSize.set(frame.renderSize)
                if await reportClock.shouldReport() {
                    await onProgress(ProcessingProgress(
                        frame: store.count, totalFrames: totalFrames,
                        timestamp: frame.timestamp, skeletons: mode.skeletons(in: scored)))
                }
            }
            try store.flush()
        } catch {
            // A run cancelled or failed partway keeps what it did score, so the next analysis of
            // the video scores only the rest.
            try? store.flush()
            let scoredSize = await firstRenderSize.value
            keep(store, of: analyzed, interval: interval, renderedPixelSize: scoredSize)
            throw error
        }

        // Pose keypoints are measured in the composition's display-orientation space (see
        // SampledFrame.renderSize), so the crop rect is computed against the frames' renderSize,
        // not the track's encoded naturalSize: on a rotated (portrait phone) clip naturalSize
        // transposes the dimensions and the aspect-ratio snap lands on a wrongly-proportioned
        // rect. No sampled frames means no keypoints, so the size is unused there —
        // `.zero` marks it unknown, which the calculator treats as unlocatable and buildClips
        // turns into the full-frame fallback.
        let renderedPixelSize = await firstRenderSize.value ?? .zero
        keep(store, of: analyzed, interval: interval, renderedPixelSize: renderedPixelSize)
        return ProcessingResult(
            detection: detectStreaming(
                frames: { store.frames() }, people: mode, renderedPixelSize: renderedPixelSize,
                duration: duration, proposer: await loadProposer()),
            asset: asset)
    }

    /// The video a run scores, and what its pose is kept under in `poseArchive`.
    private struct Analyzed {
        let video: SelectedVideo
        /// The asset's length in seconds, which every window is clamped to.
        let duration: TimeInterval
        /// The file the pose is scored from (`VideoPoseArchive.Fingerprint`); `nil` keeps nothing:
        /// no archive, or a file that couldn't be read.
        let fingerprint: VideoPoseArchive.Fingerprint?
    }

    /// A video already scored, in whole or part — by an earlier analysis the archive kept
    /// (`isKept`), or live by the camera (`video.partialPose`): scores only the times
    /// `PoseBackfill` plans for the stretches those frames miss, and detects over the two merged.
    /// The spacing is the frames' own, or the current granularity's when that is finer, so a
    /// video analyzed again at a higher granularity has the stretches between its kept frames
    /// filled in — but never finer than the file's own frames, which would ask again for frames
    /// already kept. Frames past the end of the file are dropped first: the camera keeps scoring
    /// between Stop and its own hand-off. Progress counts the frames in hand as already processed,
    /// so the bar starts where they left off. The merged take is kept in the archive — also when
    /// the run is cancelled or fails partway — unless it is the archive's own entry with nothing
    /// added.
    private func backfill(
        _ partial: PartialPoseFrames, of analyzed: Analyzed, isKept: Bool,
        people mode: PersonMode, onProgress: @escaping @Sendable (ProcessingProgress) async -> Void
    ) async throws -> ProcessingResult {
        let asset = analyzed.video.asset
        let duration = analyzed.duration
        let frameDuration = await Self.frameDuration(of: asset)
        let interval = max(min(partial.interval, 1 / Double(sampleRate)), frameDuration)
        // An unreadable store (the system may purge `tmp/` while the app is suspended) reads as
        // no live frames: the whole file is sampled instead of failing the run. Only the
        // timestamps are collected — the live frames themselves stream from the store at
        // detection, so the live take never sits in memory as an array.
        let liveTimes = partial.store.frames().map(\.timestamp).filter { $0 < duration }
        let wanted = PoseBackfill.sampleable(
            PoseBackfill.wantedTimes(scored: liveTimes, interval: interval, duration: duration),
            duration: duration, frameDuration: frameDuration)

        // The gaps are sampled into a fresh store, and detection streams the live and
        // backfilled stores merged by timestamp — neither take sits in memory as an array.
        let store = PoseFrameStore()
        defer { store.discard() }
        let frames = MergedPoseFrames(live: partial.store, backfilled: store, interval: interval, duration: duration)
        let firstRenderSize = FirstRenderSize()
        if !wanted.isEmpty {
            do {
                let infer = try await makeInference()
                let reportClock = ProgressReportClock()
                let totalFrames = liveTimes.count + wanted.count
                try await sampler.sampleFrames(from: asset, at: wanted) { frame in
                    let scored = MultiPoseFrame(
                        frameIndex: frame.frameIndex, timestamp: frame.timestamp, people: try await infer(frame))
                    try store.append(scored)
                    await firstRenderSize.set(frame.renderSize)
                    if await reportClock.shouldReport() {
                        await onProgress(ProcessingProgress(
                            frame: liveTimes.count + store.count, totalFrames: totalFrames,
                            timestamp: frame.timestamp, skeletons: mode.skeletons(in: scored)))
                    }
                }
                try store.flush()
            } catch {
                // What this run added before it stopped is kept with the frames it started from,
                // so the next analysis scores only what is still missing.
                try? store.flush()
                let scoredSize = await firstRenderSize.value ?? partial.renderedPixelSize
                keepMerged(frames, of: analyzed, interval: interval, renderedPixelSize: scoredSize)
                throw error
            }
        }

        // The file's composition size when any frame came from the file, as `run` uses; the
        // live pass's own measure of the same picture otherwise.
        let renderedPixelSize = await firstRenderSize.value ?? partial.renderedPixelSize
        if !(isKept && wanted.isEmpty) {
            keepMerged(frames, of: analyzed, interval: interval, renderedPixelSize: renderedPixelSize)
        }
        return ProcessingResult(
            detection: detectStreaming(
                frames: { AnySequence(frames) }, people: mode, renderedPixelSize: renderedPixelSize,
                duration: duration, proposer: await loadProposer()),
            asset: asset)
    }

    /// Keeps `store` as the video's pose in `poseArchive`, when there is one and the file could be
    /// fingerprinted. A run that scored nothing has no size to keep and keeps nothing.
    private func keep(
        _ store: PoseFrameStore, of analyzed: Analyzed, interval: TimeInterval, renderedPixelSize: CGSize?
    ) {
        guard let poseArchive, let fingerprint = analyzed.fingerprint, let renderedPixelSize else { return }
        poseArchive.keep(
            PartialPoseFrames(store: store, interval: interval, renderedPixelSize: renderedPixelSize),
            for: analyzed.video.assetIdentifier, fingerprint: fingerprint)
    }

    /// Keeps a merged take: written to a store of its own first, since the archive copies a file.
    private func keepMerged(
        _ frames: MergedPoseFrames, of analyzed: Analyzed, interval: TimeInterval, renderedPixelSize: CGSize
    ) {
        guard poseArchive != nil, analyzed.fingerprint != nil else { return }
        let merged = PoseFrameStore()
        defer { merged.discard() }
        do {
            for frame in frames {
                try merged.append(frame)
            }
            try merged.flush()
        } catch {
            return
        }
        keep(merged, of: analyzed, interval: interval, renderedPixelSize: renderedPixelSize)
    }

    /// The file's own frame spacing, from the track's declared rate; 0 when it declares none.
    private static func frameDuration(of asset: AVURLAsset) async -> TimeInterval {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let frameRate = try? await track.load(.nominalFrameRate), frameRate > 0
        else { return 0 }
        return 1 / Double(frameRate)
    }

    /// The spacing a whole-file run samples at: the sampler's stride over the track's frame rate,
    /// which is what a kept pose's gaps are measured against when a later run fills them.
    static func sampleInterval(of track: AVAssetTrack, sampleRate: Int) async -> TimeInterval {
        let frameRate = (try? await track.load(.nominalFrameRate)) ?? 0
        let step = VideoFrameSampler.stride(forNominalFrameRate: frameRate, sampleRate: sampleRate)
        // The sampler's own fallback for a track that declares no rate: 30 fps.
        return Double(step) / Double(frameRate > 0 ? frameRate : 30)
    }

    /// The trick model and keep layer an analysis proposes with; `nil` without a model, when the
    /// heuristic proposes and there is no band for a layer to decide.
    func loadProposer() async -> TrickProposer? {
        guard let model = await loadTrickModel() else { return nil }
        return TrickProposer(model: model, keepLayer: await loadKeepLayer())
    }

    /// Steps 4-6 for a take whose frames hold everyone the model found. Following one person,
    /// they run once over the person the model was surest of in each frame. Following everyone,
    /// the people are tracked across the take (`PersonTracker`) and they run once per person, so
    /// each person's speed is measured against their own activity and each clip frames its own
    /// person. Both frame sources call this: the file sampler above and the camera's hand-off.
    /// `duration` is the asset's length in seconds when the caller knows it
    /// (the file runs); `nil` for the camera's live inference, where no file
    /// exists yet and the windows reach triage unclamped. A non-nil duration
    /// clamps every window at the pipeline boundary, so the triage card, the
    /// export confirmation row, and the exported file all read the same
    /// window instead of the card labelling up to the trailing buffer past
    /// the clip that actually exports.
    /// With a `proposer`, its model proposes the clips, run once over each pose, its keep layer
    /// deciding the band; without one, the heuristic does.
    func detect(
        in frames: [MultiPoseFrame], people mode: PersonMode, renderedPixelSize: CGSize,
        duration: TimeInterval? = nil, proposer: TrickProposer? = nil
    ) -> DetectedClips {
        let primary = frames.map(\.primary)
        guard mode == .everyone else {
            let found = proposeClips(
                in: primary, personID: nil, renderedPixelSize: renderedPixelSize, duration: duration,
                proposer: proposer)
            return DetectedClips(
                clips: found.clips, poseFrames: primary, windowEmbeddings: found.embeddings.map { [$0] } ?? [])
        }
        return detectEveryone(
            in: personTracker.tracks(in: frames, renderedPixelSize: renderedPixelSize),
            poseFrames: primary, renderedPixelSize: renderedPixelSize, duration: duration, proposer: proposer)
    }

    /// Steps 4-6 over a take streamed from its store, one pass per step instead of one
    /// array held through all of them: the frames are re-read from disk each pass, so a
    /// long take's memory is the result the editor needs — every scored frame, in order —
    /// plus a few seconds of working set, not the take held twice over. The steps are the
    /// same ones `detect` runs, and the result is the same one: the equivalence tests pin
    /// it. `frames` must be re-iterable — the store's sequences are — because the
    /// heuristic's crop sweep passes over the take again after the signal.
    private func detectStreaming(
        frames: () -> AnySequence<MultiPoseFrame>, people mode: PersonMode,
        renderedPixelSize: CGSize, duration: TimeInterval, proposer: TrickProposer?
    ) -> DetectedClips {
        // Pass 1: the result's frames and the motion signal, in one walk. The signal
        // streamer holds a few seconds of frames; the primaries accumulate into the
        // result — the editor needs every scored frame, so this is the run's floor.
        var poseFrames: [PoseFrameResult] = []
        var signal = StreamingMotionSignal(renderedPixelSize: renderedPixelSize)
        for frame in frames() {
            let primary = frame.primary
            poseFrames.append(primary)
            signal.consume(primary)
        }
        let samples = signal.finish()

        guard mode == .everyone else {
            if proposer != nil {
                // Whole-take inference by nature: it runs over the result array, no extra
                // copy — the same call `detect` makes.
                let found = proposeClips(
                    in: poseFrames, personID: nil, renderedPixelSize: renderedPixelSize,
                    duration: duration, proposer: proposer)
                return DetectedClips(
                    clips: found.clips, poseFrames: poseFrames,
                    windowEmbeddings: found.embeddings.map { [$0] } ?? [])
            }
            let clips = heuristicClips(
                over: frames, samples: samples, renderedPixelSize: renderedPixelSize, duration: duration)
            return DetectedClips(clips: clips, poseFrames: poseFrames, windowEmbeddings: [])
        }
        return detectEveryone(
            in: personTracker.tracks(in: frames(), renderedPixelSize: renderedPixelSize),
            poseFrames: poseFrames, renderedPixelSize: renderedPixelSize, duration: duration, proposer: proposer)
    }

    /// Runs proposal per track, suppresses cross-track duplicates covering the same trick in both
    /// time and pose space, and retains only the tracks (and embeddings) that still own a clip.
    private func detectEveryone(
        in tracks: [PoseTrack], poseFrames: [PoseFrameResult], renderedPixelSize: CGSize,
        duration: TimeInterval?, proposer: TrickProposer?
    ) -> DetectedClips {
        var clips: [ProcessedClip] = []
        var people: [PoseTrack] = []
        var embeddings: [WindowEmbeddings] = []
        for track in tracks {
            let found = proposeClips(
                in: track.frames, personID: track.id, renderedPixelSize: renderedPixelSize, duration: duration,
                proposer: proposer)
            guard !found.clips.isEmpty else { continue }
            people.append(track)
            clips += found.clips
            embeddings += found.embeddings.map { [$0] } ?? []
        }
        let survivingClips = Self.deduplicateAcrossTracks(clips: clips, people: people)
        let survivingIDs = Set(survivingClips.compactMap(\.personID))
        return DetectedClips(
            clips: survivingClips,
            poseFrames: poseFrames,
            people: people.filter { survivingIDs.contains($0.id) },
            windowEmbeddings: embeddings.filter { $0.personID.map(survivingIDs.contains) ?? false })
    }

    /// Suppresses duplicate clips from different tracks that cover the same trick in both time
    /// and located pose space (for example, after a track split or bystander handoff mid-trick),
    /// while preserving simultaneous tricks by spatially distinct people.
    static func deduplicateAcrossTracks(clips: [ProcessedClip], people: [PoseTrack]) -> [ProcessedClip] {
        guard clips.count > 1 else {
            return clips.sorted { ($0.window.startTime, $0.personID ?? -1) < ($1.window.startTime, $1.personID ?? -1) }
        }
        let tracksByID = Dictionary(people.map { ($0.id, $0.frames) }, uniquingKeysWith: { _, latest in latest })
        let footprints = clips.map { ClipFootprint(clip: $0, trackFrames: $0.personID.flatMap { tracksByID[$0] }) }
        let ranked = footprints.indices.sorted { footprints[$0].outranks(footprints[$1]) }

        var kept: [Int] = []
        for index in ranked {
            let candidate = footprints[index]
            let isDuplicate = kept.contains { footprints[$0].suppresses(candidate) }
            if !isDuplicate {
                kept.append(index)
            }
        }
        return kept.map { clips[$0] }.sorted {
            ($0.window.startTime, $0.personID ?? -1) < ($1.window.startTime, $1.personID ?? -1)
        }
    }

    /// The heuristic's clips over a streamed take: its windows, from the streamed signal, then one
    /// sweep over the take collecting each frame into the windows containing it — the same
    /// window-to-frames pairing `buildClips` does, window by window. Windows are clamped before the
    /// sweep, so a frame past the asset's end cannot land in one: the batch form filters by the
    /// clamped window.
    private func heuristicClips(
        over frames: () -> AnySequence<MultiPoseFrame>, samples: [MotionSample], renderedPixelSize: CGSize,
        duration: TimeInterval
    ) -> [ProcessedClip] {
        let candidates = windowDetector.detect(in: samples)
            .compactMap { detected in
                detected.window.clamped(to: duration).map { Candidate(window: $0, confidence: detected.confidence) }
            }
            .sorted { $0.window.startTime < $1.window.startTime }
        var inWindows: [[PoseFrameResult]] = Array(repeating: [], count: candidates.count)
        for frame in frames() {
            let primary = frame.primary
            for (index, candidate) in candidates.enumerated()
            where primary.timestamp >= candidate.window.startTime && primary.timestamp <= candidate.window.endTime {
                inWindows[index].append(primary)
            }
        }
        var clips: [ProcessedClip] = []
        for (index, candidate) in candidates.enumerated() {
            clips += buildClips(
                proposed: [candidate], personID: nil, frames: inWindows[index],
                renderedPixelSize: renderedPixelSize, duration: duration)
        }
        return clips
    }

    /// Steps 4-6 over one person's frames, proposed by the trick model when one is loaded. A model
    /// that fails at inference is logged and the heuristic proposes instead, so an analysis always
    /// ends with proposals from one of the two.
    private func proposeClips(
        in frames: [PoseFrameResult], personID: Int?, renderedPixelSize: CGSize, duration: TimeInterval?,
        proposer: TrickProposer?
    ) -> (clips: [ProcessedClip], embeddings: WindowEmbeddings?) {
        if let proposer {
            do {
                var generator = SystemRandomNumberGenerator()
                let found = try proposer.proposals(
                    over: frames, duration: duration, personID: personID, rules: proposalRules, using: &generator)
                let clips = buildClips(
                    proposed: found.clips.map { Candidate(window: $0.window, confidence: $0.confidence, model: $0) },
                    personID: personID, frames: frames, renderedPixelSize: renderedPixelSize, duration: duration)
                return (clips, found.embeddings)
            } catch {
                let reason = String(describing: error)
                Self.logger.error("Trick model failed, the heuristic proposes: \(reason, privacy: .public)")
            }
        }
        let detected = windowDetector.detect(
            in: MotionSignalBuilder.buildSignal(from: frames, renderedPixelSize: renderedPixelSize))
        let clips = buildClips(
            proposed: detected.map { Candidate(window: $0.window, confidence: $0.confidence) }, personID: personID,
            frames: frames, renderedPixelSize: renderedPixelSize, duration: duration)
        return (clips, nil)
    }

    /// Steps 4-6 over frames that have already been scored, by the heuristic: motion signal,
    /// trick windows, crop rects. Both frame sources reach it — the file sampler above and the
    /// camera's live inference, whose results arrive in the same frame-normalized,
    /// display-orientation space with file-relative timestamps at the same sample rate.
    func detectClips(
        in frames: [PoseFrameResult], renderedPixelSize: CGSize, duration: TimeInterval? = nil
    ) -> [ProcessedClip] {
        proposeClips(
            in: frames, personID: nil, renderedPixelSize: renderedPixelSize, duration: duration, proposer: nil
        ).clips
    }

    /// Pairs each detected window with the sampled frames inside it and computes its crop rect.
    func buildClips(
        windows: [TrickWindow],
        frames: [PoseFrameResult],
        renderedPixelSize: CGSize,
        duration: TimeInterval? = nil
    ) -> [ProcessedClip] {
        buildClips(
            proposed: windows.map { Candidate(window: $0) }, personID: nil, frames: frames,
            renderedPixelSize: renderedPixelSize, duration: duration)
    }

    /// A window proposed for a clip, before it is clamped and cropped: how sure its proposer is
    /// (`ProcessedClip.confidence`), and the trick model's proposal when the model made it.
    private struct Candidate {
        let window: TrickWindow
        var confidence: Float?
        var model: ProposedClip?
    }

    /// Pairs each proposed window with the sampled frames inside it and computes its crop
    /// rect. A window whose frames carry no usable keypoints still becomes a clip, with a
    /// full-frame rect: the trick was detected, so dropping it would hide a real candidate from
    /// triage; the editor can tighten the crop.
    /// With a duration, windows are clamped to the asset first, and a window
    /// with nothing inside the asset is dropped: it cannot become a clip,
    /// and a zero-length window would break the looper and the export.
    private func buildClips(
        proposed: [Candidate],
        personID: Int?,
        frames: [PoseFrameResult],
        renderedPixelSize: CGSize,
        duration: TimeInterval?
    ) -> [ProcessedClip] {
        proposed.compactMap { candidate in
            var window = candidate.window
            if let duration {
                guard let clamped = window.clamped(to: duration) else { return nil }
                window = clamped
            }
            let inWindow = frames.filter {
                $0.timestamp >= window.startTime && $0.timestamp <= window.endTime
            }
            let cropRect = cropRectCalculator.cropRect(
                for: inWindow, renderedPixelSize: renderedPixelSize)
                ?? NormalizedRect(minX: 0, maxX: 1, minY: 0, maxY: 1)
            return ProcessedClip(
                window: window, cropRect: cropRect, personID: personID, proposal: candidate.model?.proposal,
                proposedFrames: candidate.model?.frames, confidence: candidate.confidence)
        }
    }

    /// Estimates how many frames the sampler will keep, for the progress denominator: the
    /// track's frame count divided by the sampler stride, rounded the way the sampler rounds —
    /// it keeps frame 0, so a 10-frame track at stride 3 yields 4 frames, not 3. Nil when the
    /// track reports no usable frame rate; the view then shows an indeterminate spinner with a
    /// counter.
    static func estimatedSampledFrames(
        of track: AVAssetTrack, sampleRate: Int = VideoFrameSampler.targetSamplesPerSecond
    ) async -> Int? {
        guard
            let timeRange = try? await track.load(.timeRange),
            timeRange.duration.isValid,
            timeRange.duration.seconds > 0,
            let frameRate = try? await track.load(.nominalFrameRate),
            frameRate > 0
        else { return nil }
        let total = Int((Float(timeRange.duration.seconds) * frameRate).rounded())
        let stride = VideoFrameSampler.stride(forNominalFrameRate: frameRate, sampleRate: sampleRate)
        return sampledFrameCount(trackFrameCount: total, stride: stride)
    }

    /// `ceil(count / stride)`, floored at 1. Requires `stride > 0`.
    static func sampledFrameCount(trackFrameCount: Int, stride: Int) -> Int {
        precondition(stride > 0, "sampledFrameCount requires stride > 0 (got \(stride))")
        return max((trackFrameCount + stride - 1) / stride, 1)
    }
}

extension ProcessingPipeline: ProcessingRunning {}

extension PersonMode {
    /// What a progress overlay draws for one frame: the followed person's skeleton, or everyone's.
    func skeletons(in frame: MultiPoseFrame) -> [[PoseKeypoint]] {
        switch self {
        case .one:
            return frame.primary.keypoints.isEmpty ? [] : [frame.primary.keypoints]
        case .everyone:
            return frame.people.map(\.keypoints)
        }
    }
}

/// The first sampled frame's render size: the composition grid the run's frames were
/// rendered onto, in display orientation. The sampler builds one composition per run, so
/// the first frame's size stands for all of them; pose keypoints are measured in this
/// space, so the crop math denormalizes against it rather than the track's encoded
/// `naturalSize`. The sampler's handler is `@Sendable` and runs off the main actor, so
/// the size crosses through this actor rather than a captured `var`. Nil when the
/// sampler produced no frame.
private actor FirstRenderSize {
    private(set) var value: CGSize?

    /// Records the first size seen; later frames keep the same composition.
    func set(_ size: CGSize) {
        if value == nil {
            value = size
        }
    }
}

/// Rate-limits progress reports. Each report hops to the main actor and republishes the view
/// model's `@Published` state, which forces a SwiftUI update; a three-minute 30 fps clip
/// samples ~1,800 frames, so reporting every one of them would serialize decoding against
/// redraws no one can read.
actor ProgressReportClock {
    private let minimumInterval: TimeInterval
    private var lastReport: TimeInterval?

    init(minimumInterval: TimeInterval = 0.1) {
        self.minimumInterval = minimumInterval
    }

    /// True for the first call and thereafter at most once per `minimumInterval`.
    func shouldReport(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if let lastReport, now - lastReport < minimumInterval {
            return false
        }
        lastReport = now
        return true
    }
}

/// Time window and located-pose footprint of one `ProcessedClip`, used by
/// `ProcessingPipeline.deduplicateAcrossTracks` to identify duplicate clips of the same trick
/// across different tracks without collapsing simultaneous tricks by spatially distinct people.
private struct ClipFootprint {
    private static let temporalIoUThreshold = 0.5
    private static let temporalContainmentThreshold = 0.7
    private static let spatialIoUThreshold = 0.3
    private static let spatialContainmentThreshold = 0.7
    private static let spatialContainmentMinIoU = 0.15

    let personID: Int?
    let window: TrickWindow
    let duration: TimeInterval
    let confidence: Float
    let locatedFrames: Int
    let inWindowFrames: [PoseFrameResult]
    let poseBox: NormalizedRect?

    init(clip: ProcessedClip, trackFrames: [PoseFrameResult]?) {
        personID = clip.personID
        window = clip.window
        duration = max(0, clip.window.endTime - clip.window.startTime)
        confidence = clip.confidence ?? 0
        let frames = (trackFrames ?? []).filter {
            $0.timestamp >= clip.window.startTime && $0.timestamp <= clip.window.endTime
        }
        inWindowFrames = frames
        locatedFrames = frames.filter { $0.usableKeypointCount >= MotionSignalBuilder.minimumSharedJoints }.count
        poseBox = Self.poseBox(in: frames)
    }

    /// Strict weak ordering: prefers the track that actually followed the athlete through the
    /// trick (more usable frames, then longer coverage, then higher confidence), with deterministic
    /// tie-breaking.
    func outranks(_ other: ClipFootprint) -> Bool {
        if locatedFrames != other.locatedFrames { return locatedFrames > other.locatedFrames }
        if duration != other.duration { return duration > other.duration }
        if confidence != other.confidence { return confidence > other.confidence }
        if window.startTime != other.window.startTime { return window.startTime < other.window.startTime }
        return (personID ?? -1) < (other.personID ?? -1)
    }

    /// True when `other` belongs to a different track and overlaps heavily in both time and
    /// located pose space.
    func suppresses(_ other: ClipFootprint) -> Bool {
        guard let myID = personID, let otherID = other.personID, myID != otherID else { return false }
        let sharedStart = max(window.startTime, other.window.startTime)
        let sharedEnd = min(window.endTime, other.window.endTime)
        let overlap = max(0, sharedEnd - sharedStart)
        let union = duration + other.duration - overlap
        let minDuration = min(duration, other.duration)
        let temporalIoU = union > 0 ? overlap / union : 0
        let temporalContainment = minDuration > 0 ? overlap / minDuration : 0
        guard temporalIoU >= Self.temporalIoUThreshold
                || temporalContainment >= Self.temporalContainmentThreshold else { return false }

        guard let myBox = poseBox, let otherBox = other.poseBox else { return false }
        if Self.boxesOverlap(myBox, otherBox) { return true }
        if let sharedMyBox = Self.poseBox(in: inWindowFrames, from: sharedStart, to: sharedEnd),
           let sharedOtherBox = Self.poseBox(in: other.inWindowFrames, from: sharedStart, to: sharedEnd) {
            return Self.boxesOverlap(sharedMyBox, sharedOtherBox)
        }
        return false
    }

    private static func boxesOverlap(_ first: NormalizedRect, _ second: NormalizedRect) -> Bool {
        let iou = PersonTracker.overlap(first, second)
        if iou >= spatialIoUThreshold { return true }
        return iou >= spatialContainmentMinIoU && boxContainment(first, second) >= spatialContainmentThreshold
    }

    private static func poseBox(
        in frames: [PoseFrameResult], from start: TimeInterval? = nil, to end: TimeInterval? = nil
    ) -> NormalizedRect? {
        let filtered: [PoseFrameResult]
        if let start, let end {
            filtered = frames.filter { $0.timestamp >= start && $0.timestamp <= end }
        } else {
            filtered = frames
        }
        let points = CropRectCalculator.locatedPoints(in: filtered)
        guard let first = points.first else { return nil }
        var minX = Float(first.x), maxX = Float(first.x)
        var minY = Float(first.y), maxY = Float(first.y)
        for point in points.dropFirst() {
            let xCoord = Float(point.x), yCoord = Float(point.y)
            minX = min(minX, xCoord)
            maxX = max(maxX, xCoord)
            minY = min(minY, yCoord)
            maxY = max(maxY, yCoord)
        }
        return NormalizedRect(minX: minX, maxX: maxX, minY: minY, maxY: maxY)
    }

    private static func boxContainment(_ first: NormalizedRect, _ second: NormalizedRect) -> Double {
        let width = max(0, Double(min(first.maxX, second.maxX) - max(first.minX, second.minX)))
        let height = max(0, Double(min(first.maxY, second.maxY) - max(first.minY, second.minY)))
        let intersection = width * height
        let smaller = min(
            Double(max(0, first.width) * max(0, first.height)),
            Double(max(0, second.width) * max(0, second.height)))
        return smaller > 0 ? intersection / smaller : 0
    }
}
