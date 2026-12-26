import AVFoundation
import CoreGraphics
import Foundation

/// One resolved source video handed from the Gallery into the Spinach patch editor.
/// Carries the resolved `AVURLAsset` (whose temporary composition export, if any, is owned by
/// `SpinachSession` and deleted on dismiss) alongside its upright geometry and track summary.
struct SpinachSourceClip: Identifiable, Sendable {
    let id: UUID
    let assetIdentifier: String
    let asset: AVURLAsset
    let sourceDuration: TimeInterval
    let displaySize: CGSize
    let hasAudio: Bool

    init(
        id: UUID = UUID(),
        assetIdentifier: String,
        asset: AVURLAsset,
        sourceDuration: TimeInterval,
        displaySize: CGSize,
        hasAudio: Bool
    ) {
        self.id = id
        self.assetIdentifier = assetIdentifier
        self.asset = asset
        self.sourceDuration = sourceDuration
        self.displaySize = displaySize
        self.hasAudio = hasAudio
    }
}

/// An active Spinach editing session launched from the Gallery with two or more resolved videos.
struct SpinachSession: Identifiable, Sendable {
    let id: UUID
    let sources: [SpinachSourceClip]

    init(id: UUID = UUID(), sources: [SpinachSourceClip]) {
        self.id = id
        self.sources = sources
    }
}

/// Progress reported while resolving multiple selected gallery videos for a Spinach session.
struct SpinachResolutionProgress: Equatable, Sendable {
    let currentIndex: Int
    let totalCount: Int
    var phase: ResolutionProgress?

    var statusTitle: String {
        switch phase {
        case .downloading:
            return String(localized: "Downloading clip \(currentIndex + 1) of \(totalCount)…")
        case .exporting, .none:
            return String(localized: "Preparing clip \(currentIndex + 1) of \(totalCount)…")
        }
    }

    var downloadProgress: Double? {
        if case .downloading(let fraction) = phase {
            return fraction
        }
        return nil
    }
}

/// Which clip range the Spinach trim bar currently controls.
enum SpinachRangeScope: Equatable, Sendable {
    /// Adjusts only the currently selected clip's start and end range.
    case single
    /// Adjusts one shared absolute start/end window applied to every clip, clamped to each
    /// clip's own duration.
    case all
}

/// Pure, AVFoundation-free representation of one clip inside the Spinach sequence, with its
/// editable `[startTime, endTime]` trim window.
struct SpinachClip: Identifiable, Equatable, Sendable {
    /// Shortest allowed trimmed range for a clip (unless the source video itself is shorter).
    static let minimumDuration: TimeInterval = 0.2

    let id: UUID
    let assetIdentifier: String
    let sourceDuration: TimeInterval
    var window: TrickWindow
    let displaySize: CGSize
    let hasAudio: Bool

    init(
        id: UUID = UUID(),
        assetIdentifier: String,
        sourceDuration: TimeInterval,
        window: TrickWindow? = nil,
        displaySize: CGSize = CGSize(width: 1080, height: 1920),
        hasAudio: Bool = true
    ) {
        let safeDuration = sourceDuration.isFinite && sourceDuration > 0 ? sourceDuration : Self.minimumDuration
        self.id = id
        self.assetIdentifier = assetIdentifier
        self.sourceDuration = safeDuration
        if let window {
            self.window = Self.clampedWindow(
                requestedStart: window.startTime,
                requestedEnd: window.endTime,
                duration: safeDuration
            )
        } else {
            self.window = TrickWindow(startTime: 0, endTime: safeDuration)
        }
        self.displaySize = displaySize
        self.hasAudio = hasAudio
    }

    /// Effective minimum trimmed duration for this clip, never exceeding `sourceDuration`.
    var effectiveMinimumDuration: TimeInterval {
        min(Self.minimumDuration, sourceDuration)
    }

    /// Trimmed duration contributed to the stitched output.
    var trimmedDuration: TimeInterval {
        max(0, window.endTime - window.startTime)
    }

    /// Clamps an arbitrary requested `[requestedStart, requestedEnd]` window into `[0, duration]`
    /// while guaranteeing at least `min(minimumDuration, duration)` length. Used both for
    /// single-clip trimming and for applying the shared all-clips absolute range across clips of
    /// different lengths.
    static func clampedWindow(
        requestedStart: TimeInterval,
        requestedEnd: TimeInterval,
        duration: TimeInterval,
        minimumDuration: TimeInterval = SpinachClip.minimumDuration
    ) -> TrickWindow {
        let safeDuration = duration.isFinite && duration > 0 ? duration : 0
        guard safeDuration > 0 else {
            return TrickWindow(startTime: 0, endTime: 0)
        }
        let minLength = min(max(0, minimumDuration), safeDuration)
        let finiteEnd = requestedEnd.isFinite ? requestedEnd : safeDuration
        let finiteStart = requestedStart.isFinite ? requestedStart : 0
        let clampedEnd = min(max(finiteEnd, minLength), safeDuration)
        let maxStart = max(0, clampedEnd - minLength)
        let clampedStart = min(max(finiteStart, 0), maxStart)
        return TrickWindow(startTime: clampedStart, endTime: clampedEnd)
    }

    /// Clamps a new start time while holding `window.endTime` fixed.
    func trimmingStart(to newStart: TimeInterval) -> TrickWindow {
        let safeStart = newStart.isFinite ? newStart : 0
        let maxStart = max(0, window.endTime - effectiveMinimumDuration)
        return TrickWindow(
            startTime: min(max(safeStart, 0), maxStart),
            endTime: window.endTime
        )
    }

    /// Clamps a new end time while holding `window.startTime` fixed.
    func trimmingEnd(to newEnd: TimeInterval) -> TrickWindow {
        let safeEnd = newEnd.isFinite ? newEnd : sourceDuration
        let minEnd = min(sourceDuration, window.startTime + effectiveMinimumDuration)
        return TrickWindow(
            startTime: window.startTime,
            endTime: min(max(safeEnd, minEnd), sourceDuration)
        )
    }

    /// Cumulative start offset of each clip in the sequential stitched montage.
    static func segmentOffsets(for clips: [SpinachClip]) -> [TimeInterval] {
        var cursor: TimeInterval = 0
        var offsets: [TimeInterval] = []
        offsets.reserveCapacity(clips.count)
        for clip in clips {
            offsets.append(cursor)
            cursor += clip.trimmedDuration
        }
        return offsets
    }

    /// Total duration of the stitched montage across all clips.
    static func totalDuration(for clips: [SpinachClip]) -> TimeInterval {
        clips.reduce(0) { $0 + $1.trimmedDuration }
    }

    /// Longest source duration among `clips`, used as the master timeline upper bound in All
    /// Clips mode.
    static func maxSourceDuration(for clips: [SpinachClip]) -> TimeInterval {
        clips.map(\.sourceDuration).max() ?? 0
    }

    /// Shortest source duration among `clips`, used to tell whether the shared window clamps any
    /// shorter clip.
    static func minSourceDuration(for clips: [SpinachClip]) -> TimeInterval {
        clips.map(\.sourceDuration).min() ?? 0
    }

    /// Maps a playback timestamp in the stitched composition back to the clip index playing at
    /// that moment and the source timestamp inside that clip.
    static func sourcePosition(
        atCompositionTime time: TimeInterval,
        in clips: [SpinachClip]
    ) -> (index: Int, sourceTime: TimeInterval)? {
        guard !clips.isEmpty else { return nil }
        let clampedTime = max(0, time.isFinite ? time : 0)
        var cursor: TimeInterval = 0
        for (index, clip) in clips.enumerated() {
            let nextCursor = cursor + clip.trimmedDuration
            if clampedTime < nextCursor || index == clips.count - 1 {
                let localOffset = min(max(0, clampedTime - cursor), clip.trimmedDuration)
                return (index, clip.window.startTime + localOffset)
            }
            cursor = nextCursor
        }
        return nil
    }
}
