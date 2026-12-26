import AVFoundation
import CoreGraphics
import Foundation

/// One segment to stitch sequentially into a Spinach collage video.
struct SpinachExportSegment: Sendable {
    let asset: AVURLAsset
    let window: TrickWindow
}

/// A built in-memory stitched composition and its matching video composition, shared between the
/// live preview player and `SpinachExporter` so preview and exported pixels always agree.
struct SpinachBuiltComposition {
    let composition: AVMutableComposition
    let videoComposition: AVMutableVideoComposition
    let outputSize: CGSize
    let totalDuration: CMTime
}

/// Typed failures for Spinach collage composition and export.
enum SpinachExportError: LocalizedError, Equatable {
    case emptySequence
    case noVideoTrack
    case invalidTimeRange
    case exportFailed(reason: String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .emptySequence:
            return "Select at least one clip to export."
        case .noVideoTrack:
            return "One of the selected videos has no video track."
        case .invalidTimeRange:
            return "One of the clips has an invalid trim range."
        case .exportFailed(let reason):
            return "Couldn't export the patched video. (\(reason))"
        case .cancelled:
            return "The export was cancelled."
        }
    }
}

/// Stitches multiple trimmed video clips sequentially into one continuous MP4 video using
/// `AVMutableComposition` and `AVAssetExportSession`. Also builds the in-memory composition for
/// live playback preview so preview framing and exported framing never diverge.
actor SpinachExporter {
    /// Progress poll interval matching `ClipExporter`.
    private static let progressPollNanoseconds: UInt64 = 100_000_000

    /// Builds a stitched `AVMutableComposition` + `AVMutableVideoComposition` for `segments`.
    /// Every segment is uprighted and aspect-fitted onto one shared output canvas derived from
    /// the first segment's upright dimensions.
    static func buildComposition(
        segments: [SpinachExportSegment],
        includeAudio: Bool
    ) async throws -> SpinachBuiltComposition {
        guard !segments.isEmpty else {
            throw SpinachExportError.emptySequence
        }

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw SpinachExportError.exportFailed(reason: "couldn't create composition video track")
        }
        let audioTrack = includeAudio
            ? composition.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            : nil

        var outputSize: CGSize?
        var instructions: [AVMutableVideoCompositionInstruction] = []
        var cursor = CMTime.zero
        var insertedAnyAudio = false
        var maxNominalFPS: Float = 30

        for segment in segments {
            try Task.checkCancellation()
            let loaded = try await loadSegment(segment)
            if loaded.nominalFPS.isFinite && loaded.nominalFPS > maxNominalFPS {
                maxNominalFPS = loaded.nominalFPS
            }
            let canvas = outputSize ?? SpinachExportGeometry.outputSize(
                forReferenceDisplaySize: loaded.displayedSize
            )
            outputSize = canvas
            let outcome = try insertSegment(
                loaded, intoVideo: videoTrack, audio: audioTrack, at: cursor, canvas: canvas
            )
            insertedAnyAudio = insertedAnyAudio || outcome.insertedAudio
            instructions.append(outcome.instruction)
            cursor = CMTimeAdd(cursor, outcome.duration)
        }

        if let audioTrack, !insertedAnyAudio {
            composition.removeTrack(audioTrack)
        }
        guard let finalOutputSize = outputSize, cursor > .zero else {
            throw SpinachExportError.invalidTimeRange
        }
        let videoComposition = makeVideoComposition(
            renderSize: finalOutputSize, maxNominalFPS: maxNominalFPS, instructions: instructions
        )
        return SpinachBuiltComposition(
            composition: composition,
            videoComposition: videoComposition,
            outputSize: finalOutputSize,
            totalDuration: cursor
        )
    }

    private static func makeVideoComposition(
        renderSize: CGSize,
        maxNominalFPS: Float,
        instructions: [AVMutableVideoCompositionInstruction]
    ) -> AVMutableVideoComposition {
        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: maxNominalFPS >= 50 ? 60 : 30)
        videoComposition.instructions = instructions
        return videoComposition
    }

    private struct LoadedSegment {
        let videoTrack: AVAssetTrack
        let audioTrack: AVAssetTrack?
        let naturalSize: CGSize
        let preferredTransform: CGAffineTransform
        let displayedSize: CGSize
        let nominalFPS: Float
        let ranges: ClipInsertRanges
    }

    private struct InsertedSegment {
        let instruction: AVMutableVideoCompositionInstruction
        let duration: CMTime
        let insertedAudio: Bool
    }

    private static func loadSegment(_ segment: SpinachExportSegment) async throws -> LoadedSegment {
        let videoTracks = try await segment.asset.loadTracks(withMediaType: .video)
        guard let sourceVideo = videoTracks.first else {
            throw SpinachExportError.noVideoTrack
        }
        let assetDuration = try await segment.asset.load(.duration)
        let naturalSize = try await sourceVideo.load(.naturalSize)
        let preferredTransform = try await sourceVideo.load(.preferredTransform)
        let videoTrackRange = try await sourceVideo.load(.timeRange)
        let nominalFPS = (try? await sourceVideo.load(.nominalFrameRate)) ?? 30
        let sourceAudio = try? await segment.asset.loadTracks(withMediaType: .audio).first
        let audioTrackRange: CMTimeRange?
        if let sourceAudio {
            audioTrackRange = try? await sourceAudio.load(.timeRange)
        } else {
            audioTrackRange = nil
        }

        let clamped = SpinachClip.clampedWindow(
            requestedStart: segment.window.startTime,
            requestedEnd: segment.window.endTime,
            duration: assetDuration.seconds
        )
        let trimRange = CMTimeRange(
            start: CMTime(seconds: clamped.startTime, preferredTimescale: 600),
            end: CMTime(seconds: clamped.endTime, preferredTimescale: 600)
        )
        guard let ranges = ClipExporter.insertRanges(
            trim: trimRange,
            videoTrack: videoTrackRange,
            audioTrack: audioTrackRange
        ) else {
            throw SpinachExportError.invalidTimeRange
        }
        let geometry = VideoTrackGeometry(
            naturalSize: naturalSize,
            preferredTransform: preferredTransform
        )
        return LoadedSegment(
            videoTrack: sourceVideo,
            audioTrack: sourceAudio,
            naturalSize: naturalSize,
            preferredTransform: preferredTransform,
            displayedSize: geometry.displayedSize,
            nominalFPS: nominalFPS,
            ranges: ranges
        )
    }

    private static func insertSegment(
        _ loaded: LoadedSegment,
        intoVideo compositionVideoTrack: AVMutableCompositionTrack,
        audio compositionAudioTrack: AVMutableCompositionTrack?,
        at cursor: CMTime,
        canvas: CGSize
    ) throws -> InsertedSegment {
        try compositionVideoTrack.insertTimeRange(loaded.ranges.video, of: loaded.videoTrack, at: cursor)
        var insertedAudio = false
        if let compositionAudioTrack,
           let sourceAudio = loaded.audioTrack,
           loaded.ranges.audio.duration > .zero {
            let audioInsertionTime = CMTimeAdd(cursor, loaded.ranges.audioOffset)
            try? compositionAudioTrack.insertTimeRange(
                loaded.ranges.audio, of: sourceAudio, at: audioInsertionTime
            )
            insertedAudio = true
        }
        let segmentDuration = loaded.ranges.video.duration
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(
            assetTrack: compositionVideoTrack
        )
        let fitTransform = SpinachExportGeometry.aspectFitTransform(
            naturalSize: loaded.naturalSize,
            preferredTransform: loaded.preferredTransform,
            outputSize: canvas
        )
        layerInstruction.setTransform(fitTransform, at: cursor)

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: cursor, duration: segmentDuration)
        instruction.layerInstructions = [layerInstruction]
        return InsertedSegment(
            instruction: instruction,
            duration: segmentDuration,
            insertedAudio: insertedAudio
        )
    }

    /// Exports `segments` sequentially into an MP4 file inside `directory`.
    func export(
        segments: [SpinachExportSegment],
        includeAudio: Bool,
        to directory: URL,
        fileName: String = "spinach-\(UUID().uuidString).mp4",
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        let built = try await Self.buildComposition(segments: segments, includeAudio: includeAudio)
        try Task.checkCancellation()

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let outputURL = directory.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: outputURL)

        guard let session = AVAssetExportSession(
            asset: built.composition,
            presetName: AVAssetExportPresetHighestQuality
        ) else {
            throw SpinachExportError.exportFailed(reason: "couldn't create export session")
        }
        session.outputURL = outputURL
        session.outputFileType = .mp4
        session.videoComposition = built.videoComposition
        session.shouldOptimizeForNetworkUse = true

        let box = SpinachExportSessionBox(session)
        let pollTask = Task {
            while !Task.isCancelled {
                progress?(Double(box.session.progress))
                try? await Task.sleep(nanoseconds: Self.progressPollNanoseconds)
            }
        }
        defer { pollTask.cancel() }

        await withTaskCancellationHandler {
            await box.session.export()
        } onCancel: {
            box.session.cancelExport()
        }

        if Task.isCancelled || box.session.status == .cancelled {
            try? FileManager.default.removeItem(at: outputURL)
            throw SpinachExportError.cancelled
        }

        guard box.session.status == .completed else {
            try? FileManager.default.removeItem(at: outputURL)
            let reason = box.session.error?.localizedDescription ?? "status \(box.session.status.rawValue)"
            throw SpinachExportError.exportFailed(reason: reason)
        }

        progress?(1.0)
        return outputURL
    }
}

/// Carries a non-`Sendable` `AVAssetExportSession` across the cancellation and progress-polling
/// closures, matching `ClipExporter`'s pattern under strict concurrency.
private struct SpinachExportSessionBox: @unchecked Sendable {
    let session: AVAssetExportSession

    init(_ session: AVAssetExportSession) {
        self.session = session
    }
}
