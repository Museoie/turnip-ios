import AVFoundation
import Foundation
import UIKit

/// Drives the Spinach patch editor: clip ordering, per-clip and all-clips range trimming,
/// live sequential composition preview, audio toggle, and MP4 export + save to Photos.
@MainActor
final class SpinachViewModel: ObservableObject {
    typealias ExportPatch = @Sendable (
        _ segments: [SpinachExportSegment],
        _ includeAudio: Bool,
        _ directory: URL,
        _ progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL

    typealias SaveVideoToPhotos = @Sendable (
        _ fileURL: URL,
        _ albumTitle: String?
    ) async throws -> String

    @Published private(set) var clips: [SpinachClip]
    @Published private(set) var selectedClipID: UUID?
    @Published private(set) var rangeScope: SpinachRangeScope = .single
    @Published private(set) var sharedWindow: TrickWindow
    @Published private(set) var includeAudio = true
    @Published private(set) var isPlaying = true
    @Published private(set) var isTrimming = false
    /// Playhead position on the currently active trim slider (`selectedClip`'s source time in
    /// `.single` mode, or `selectedClip`'s clamped source time in `.all` mode).
    @Published private(set) var playbackTime: TimeInterval = 0
    /// 0-based index of the clip currently playing in the stitched preview.
    @Published private(set) var activePlaybackClipIndex = 0
    @Published private(set) var exportProgress: Double?
    @Published private(set) var isSavingToPhotos = false
    @Published private(set) var addClipsResolution: SpinachResolutionProgress?
    @Published var addClipsErrorMessage: String?
    @Published var savedNoticeVisible = false
    @Published var errorMessage: String?
    @Published private(set) var hasSavedExport = false

    /// Player backing the preview surface.
    let player = AVPlayer()

    private var sourceAssets: [UUID: AVURLAsset]
    private var addedSourceAssets: [AVURLAsset] = []
    private let exportPatch: ExportPatch
    private let saveVideoToPhotos: SaveVideoToPhotos
    private let albumDestination: @MainActor () -> String?
    private let playbackEnabled: Bool

    private var previewBuildTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var addClipsTask: Task<Void, Never>?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var previewClipSnapshot: [SpinachClip] = []
    private var activeTrimAssetID: UUID?
    private var resumePlayingAfterTrim = true
    private var resumePlayingAfterPicker = false

    /// Production initializer launched from `HomeView` with resolved gallery videos.
    convenience init(
        session: SpinachSession,
        exportPatch: @escaping ExportPatch = { segments, includeAudio, directory, progress in
            try await SpinachExporter().export(
                segments: segments,
                includeAudio: includeAudio,
                to: directory,
                progress: progress
            )
        },
        saveVideoToPhotos: @escaping SaveVideoToPhotos = { fileURL, albumTitle in
            try await ClipPhotosSaver().saveVideo(at: fileURL, albumTitle: albumTitle)
        },
        albumDestination: (@MainActor () -> String?)? = nil
    ) {
        let clips = session.sources.map { source in
            SpinachClip(
                id: source.id,
                assetIdentifier: source.assetIdentifier,
                sourceDuration: source.sourceDuration,
                displaySize: source.displaySize,
                hasAudio: source.hasAudio
            )
        }
        let assets = Dictionary(uniqueKeysWithValues: session.sources.map { ($0.id, $0.asset) })
        let resolvedAlbumDestination: @MainActor () -> String? = albumDestination ?? {
            TurnipSettingsStore.shared.current.albumDestination
        }
        self.init(
            clips: clips,
            sourceAssets: assets,
            playbackEnabled: true,
            exportPatch: exportPatch,
            saveVideoToPhotos: saveVideoToPhotos,
            albumDestination: resolvedAlbumDestination
        )
    }

    /// Testable initializer accepting pure `SpinachClip` values without requiring live `AVURLAsset`s.
    init(
        clips: [SpinachClip],
        sourceAssets: [UUID: AVURLAsset] = [:],
        playbackEnabled: Bool = false,
        exportPatch: @escaping ExportPatch = { _, _, _, _ in
            throw SpinachExportError.exportFailed(reason: "exporter unavailable")
        },
        saveVideoToPhotos: @escaping SaveVideoToPhotos = { _, _ in "" },
        albumDestination: @escaping @MainActor () -> String? = { nil }
    ) {
        self.clips = clips
        self.selectedClipID = clips.first?.id
        let maxDuration = SpinachClip.maxSourceDuration(for: clips)
        self.sharedWindow = TrickWindow(startTime: 0, endTime: maxDuration)
        self.sourceAssets = sourceAssets
        self.playbackEnabled = playbackEnabled
        self.exportPatch = exportPatch
        self.saveVideoToPhotos = saveVideoToPhotos
        self.albumDestination = albumDestination
        self.player.actionAtItemEnd = .none
    }

    deinit {
        previewBuildTask?.cancel()
        exportTask?.cancel()
        addClipsTask?.cancel()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        for asset in addedSourceAssets {
            PhotoVideoResolver.deleteTemporaryExport(for: asset)
        }
    }

    // MARK: - Derived state

    var selectedClipIndex: Int? {
        guard let selectedClipID else { return nil }
        return clips.firstIndex { $0.id == selectedClipID }
    }

    var selectedClip: SpinachClip? {
        selectedClipIndex.map { clips[$0] }
    }

    var totalDuration: TimeInterval {
        SpinachClip.totalDuration(for: clips)
    }

    var maxSourceDuration: TimeInterval {
        SpinachClip.maxSourceDuration(for: clips)
    }

    var minSourceDuration: TimeInterval {
        SpinachClip.minSourceDuration(for: clips)
    }

    /// Active trim slider's outer bounds (`0...clip.sourceDuration` in `.single`,
    /// `0...maxSourceDuration` in `.all`).
    var activeTimelineRange: ClosedRange<TimeInterval> {
        switch rangeScope {
        case .single:
            let duration = selectedClip?.sourceDuration ?? 0
            return 0...max(duration, SpinachClip.minimumDuration)
        case .all:
            return 0...max(maxSourceDuration, SpinachClip.minimumDuration)
        }
    }

    /// Active trim slider's current `[startTime, endTime]` window.
    var activeWindow: TrickWindow {
        switch rangeScope {
        case .single:
            return selectedClip?.window ?? TrickWindow(startTime: 0, endTime: 0)
        case .all:
            return sharedWindow
        }
    }

    /// Whether the shared all-clips window exceeds at least one shorter clip's duration.
    var sharedWindowClampsShorterClips: Bool {
        rangeScope == .all
            && clips.count > 1
            && (sharedWindow.endTime > minSourceDuration + 0.01
                || sharedWindow.startTime > minSourceDuration - SpinachClip.minimumDuration)
    }

    var isExporting: Bool {
        exportProgress != nil || isSavingToPhotos
    }

    var isAddingClips: Bool {
        addClipsResolution != nil
    }

    var canAddClips: Bool {
        !isExporting && !isAddingClips && !isTrimming
    }

    var canRemoveSelectedClip: Bool {
        clips.count > 1 && selectedClipIndex != nil && !isExporting && !isAddingClips
    }

    var canMoveSelectedClipLeft: Bool {
        guard let index = selectedClipIndex else { return false }
        return index > 0 && !isExporting && !isAddingClips
    }

    var canMoveSelectedClipRight: Bool {
        guard let index = selectedClipIndex else { return false }
        return index < clips.count - 1 && !isExporting && !isAddingClips
    }

    func sourceAsset(for clipID: UUID) -> AVURLAsset? {
        sourceAssets[clipID]
    }

    var summaryLabel: String {
        let countText = clips.count == 1
            ? String(localized: "1 clip")
            : String(localized: "\(clips.count) clips")
        let durationText = ClipDurationFormatter.string(from: totalDuration)
        return "\(countText) · \(durationText)"
    }

    // MARK: - Lifecycle

    func start() {
        guard playbackEnabled else { return }
        installPlayerObservers()
        rebuildPreview(seekToClipIndex: selectedClipIndex ?? 0, autoPlay: true)
    }

    func stop() {
        previewBuildTask?.cancel()
        exportTask?.cancel()
        addClipsTask?.cancel()
        player.pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player.replaceCurrentItem(with: nil)
    }

    /// Deletes temporary composition exports created for clips added after the session started.
    func cleanupAddedTemporaryExports() {
        for asset in addedSourceAssets {
            PhotoVideoResolver.deleteTemporaryExport(for: asset)
        }
        addedSourceAssets.removeAll()
    }

    // MARK: - Editing actions

    func selectClip(_ id: UUID) {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return }
        selectedClipID = id
        activePlaybackClipIndex = index
        playbackTime = clips[index].window.startTime
        if playbackEnabled && !isTrimming {
            seekComposition(toClipIndex: index)
        }
    }

    func setRangeScope(_ scope: SpinachRangeScope) {
        guard !isExporting, !isAddingClips, scope != rangeScope else { return }
        rangeScope = scope
        if scope == .all {
            let maxDur = maxSourceDuration
            sharedWindow = SpinachClip.clampedWindow(
                requestedStart: sharedWindow.startTime,
                requestedEnd: sharedWindow.endTime,
                duration: maxDur
            )
        }
    }

    /// Updates the start time of either the selected clip (`.single`) or all clips (`.all`),
    /// returning the clamped start time applied to the active timeline.
    @discardableResult
    func trimStart(to newStart: TimeInterval) -> TimeInterval {
        guard !isExporting, !isAddingClips else { return activeWindow.startTime }
        beginTrimIfNeeded()
        switch rangeScope {
        case .single:
            guard let index = selectedClipIndex else { return activeWindow.startTime }
            clips[index].window = clips[index].trimmingStart(to: newStart)
            let target = clips[index].window.startTime
            playbackTime = target
            scrubFocusedClip(to: target)
            return target
        case .all:
            let maxDur = maxSourceDuration
            let minLen = min(SpinachClip.minimumDuration, maxDur)
            let safeStart = newStart.isFinite ? newStart : 0
            let clampedStart = min(max(safeStart, 0), max(0, sharedWindow.endTime - minLen))
            sharedWindow = TrickWindow(startTime: clampedStart, endTime: sharedWindow.endTime)
            applySharedWindowToAllClips()
            playbackTime = clampedStart
            if let focused = selectedClip {
                scrubFocusedClip(to: focused.window.startTime)
            }
            return clampedStart
        }
    }

    /// Updates the end time of either the selected clip (`.single`) or all clips (`.all`),
    /// returning the clamped end time applied to the active timeline.
    @discardableResult
    func trimEnd(to newEnd: TimeInterval) -> TimeInterval {
        guard !isExporting, !isAddingClips else { return activeWindow.endTime }
        beginTrimIfNeeded()
        switch rangeScope {
        case .single:
            guard let index = selectedClipIndex else { return activeWindow.endTime }
            clips[index].window = clips[index].trimmingEnd(to: newEnd)
            let target = clips[index].window.endTime
            playbackTime = target
            scrubFocusedClip(to: target)
            return target
        case .all:
            let maxDur = maxSourceDuration
            let minLen = min(SpinachClip.minimumDuration, maxDur)
            let safeEnd = newEnd.isFinite ? newEnd : maxDur
            let clampedEnd = min(max(safeEnd, min(maxDur, sharedWindow.startTime + minLen)), maxDur)
            sharedWindow = TrickWindow(startTime: sharedWindow.startTime, endTime: clampedEnd)
            applySharedWindowToAllClips()
            playbackTime = clampedEnd
            if let focused = selectedClip {
                scrubFocusedClip(to: focused.window.endTime)
            }
            return clampedEnd
        }
    }

    /// Ends an interactive trim drag and rebuilds the stitched preview composition.
    func finishTrim() {
        guard isTrimming else { return }
        isTrimming = false
        activeTrimAssetID = nil
        if playbackEnabled {
            rebuildPreview(
                seekToClipIndex: selectedClipIndex ?? 0,
                autoPlay: resumePlayingAfterTrim
            )
        }
    }

    /// Resets either the selected clip's range (`.single`) or every clip's range (`.all`) back to
    /// full source length.
    func resetRange() {
        guard !isExporting, !isAddingClips else { return }
        switch rangeScope {
        case .single:
            guard let index = selectedClipIndex else { return }
            clips[index].window = TrickWindow(startTime: 0, endTime: clips[index].sourceDuration)
            playbackTime = 0
        case .all:
            sharedWindow = TrickWindow(startTime: 0, endTime: maxSourceDuration)
            for index in clips.indices {
                clips[index].window = TrickWindow(
                    startTime: 0, endTime: clips[index].sourceDuration
                )
            }
            playbackTime = 0
        }
        if playbackEnabled {
            rebuildPreview(seekToClipIndex: selectedClipIndex ?? 0, autoPlay: isPlaying)
        }
    }

    /// Moves the currently selected clip left (`-1`) or right (`+1`) in the sequence.
    func moveSelectedClip(by offset: Int) {
        guard let currentIndex = selectedClipIndex else { return }
        moveClip(from: currentIndex, to: currentIndex + offset)
    }

    /// Moves a clip from `sourceIndex` to `destinationIndex`, keeping it selected.
    func moveClip(from sourceIndex: Int, to destinationIndex: Int) {
        guard clips.indices.contains(sourceIndex),
              clips.indices.contains(destinationIndex),
              sourceIndex != destinationIndex
        else { return }
        let clip = clips.remove(at: sourceIndex)
        clips.insert(clip, at: destinationIndex)
        selectedClipID = clip.id
        activePlaybackClipIndex = destinationIndex
        if playbackEnabled {
            rebuildPreview(seekToClipIndex: destinationIndex, autoPlay: isPlaying)
        }
    }

    /// Removes a clip from the sequence (keeping at least one clip).
    func removeClip(_ id: UUID) {
        guard clips.count > 1,
              let index = clips.firstIndex(where: { $0.id == id })
        else { return }
        clips.remove(at: index)
        if selectedClipID == id {
            let nextIndex = min(index, clips.count - 1)
            selectedClipID = clips[nextIndex].id
            activePlaybackClipIndex = nextIndex
        }
        let newMax = maxSourceDuration
        sharedWindow = SpinachClip.clampedWindow(
            requestedStart: sharedWindow.startTime,
            requestedEnd: min(sharedWindow.endTime, newMax),
            duration: newMax
        )
        if playbackEnabled {
            rebuildPreview(seekToClipIndex: selectedClipIndex ?? 0, autoPlay: isPlaying)
        }
    }

    /// Appends newly resolved source clips to the end of the montage, tracks their temporary
    /// exports for cleanup on dismiss, and selects the first added clip.
    func appendSources(_ newSources: [SpinachSourceClip]) {
        guard !newSources.isEmpty else { return }
        let newClips = newSources.map { source in
            SpinachClip(
                id: source.id,
                assetIdentifier: source.assetIdentifier,
                sourceDuration: source.sourceDuration,
                displaySize: source.displaySize,
                hasAudio: source.hasAudio
            )
        }
        let newAssets = Dictionary(uniqueKeysWithValues: newSources.map { ($0.id, $0.asset) })
        addedSourceAssets.append(contentsOf: newSources.map(\.asset))
        appendClips(newClips, assets: newAssets)
    }

    /// Pure clip-append mutation: adds `newClips` to the sequence, applies the active shared trim
    /// window when in `.all` scope with a non-full window (or expands `sharedWindow` if it was
    /// untrimmed), selects the first added clip, and rebuilds the preview.
    func appendClips(_ newClips: [SpinachClip], assets: [UUID: AVURLAsset] = [:]) {
        guard !newClips.isEmpty, !isExporting, !isTrimming else { return }
        let oldMaxDuration = maxSourceDuration
        let wasFullSharedWindow = sharedWindow.startTime == 0
            && abs(sharedWindow.endTime - oldMaxDuration) < 0.001
        let preparedClips: [SpinachClip]
        if rangeScope == .all && !wasFullSharedWindow {
            preparedClips = newClips.map { clip in
                var adjusted = clip
                adjusted.window = SpinachClip.clampedWindow(
                    requestedStart: sharedWindow.startTime,
                    requestedEnd: sharedWindow.endTime,
                    duration: clip.sourceDuration
                )
                return adjusted
            }
        } else {
            preparedClips = newClips
        }

        let firstAddedIndex = clips.count
        clips.append(contentsOf: preparedClips)
        for (id, asset) in assets {
            sourceAssets[id] = asset
        }
        if wasFullSharedWindow {
            sharedWindow = TrickWindow(startTime: 0, endTime: maxSourceDuration)
        }

        let firstAdded = clips[firstAddedIndex]
        selectedClipID = firstAdded.id
        activePlaybackClipIndex = firstAddedIndex
        playbackTime = firstAdded.window.startTime
        if playbackEnabled {
            rebuildPreview(seekToClipIndex: firstAddedIndex, autoPlay: isPlaying)
        }
    }

    /// Resolves `identifiers` via `resolve` and appends the resulting clips to the montage.
    func addClips(
        identifiers: [String],
        resolve: @escaping @MainActor (
            _ identifiers: [String],
            _ onProgress: @escaping @MainActor (SpinachResolutionProgress) -> Void
        ) async throws -> [SpinachSourceClip]
    ) {
        guard !identifiers.isEmpty, canAddClips else { return }
        let shouldResumePlayback = resumePlayingAfterPicker || isPlaying
        resumePlayingAfterPicker = false
        if playbackEnabled && isPlaying {
            player.pause()
            isPlaying = false
        }
        addClipsErrorMessage = nil
        addClipsResolution = SpinachResolutionProgress(
            currentIndex: 0, totalCount: identifiers.count, phase: nil
        )
        addClipsTask = Task {
            defer {
                addClipsResolution = nil
                addClipsTask = nil
            }
            do {
                let resolved = try await resolve(identifiers) { [weak self] progress in
                    self?.addClipsResolution = progress
                }
                guard !Task.isCancelled else {
                    for source in resolved {
                        PhotoVideoResolver.deleteTemporaryExport(for: source.asset)
                    }
                    restorePlaybackIfNeeded(shouldResumePlayback)
                    return
                }
                guard !resolved.isEmpty else {
                    addClipsErrorMessage = String(localized: "Selected videos are no longer available.")
                    restorePlaybackIfNeeded(shouldResumePlayback)
                    return
                }
                isPlaying = shouldResumePlayback
                appendSources(resolved)
            } catch is CancellationError {
                restorePlaybackIfNeeded(shouldResumePlayback)
            } catch {
                addClipsErrorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                restorePlaybackIfNeeded(shouldResumePlayback)
            }
        }
    }

    func cancelAddClips() {
        addClipsTask?.cancel()
    }

    func pauseForPicker() {
        resumePlayingAfterPicker = isPlaying
        if playbackEnabled && isPlaying {
            player.pause()
            isPlaying = false
        }
    }

    func resumeAfterPickerCancelled() {
        let shouldResume = resumePlayingAfterPicker
        resumePlayingAfterPicker = false
        restorePlaybackIfNeeded(shouldResume)
    }

    private func restorePlaybackIfNeeded(_ shouldResume: Bool) {
        guard playbackEnabled, shouldResume, !isExporting, !isTrimming else { return }
        isPlaying = true
        player.play()
    }

    func toggleAudio() {
        includeAudio.toggle()
        player.isMuted = !includeAudio
    }

    func togglePlayPause() {
        isPlaying.toggle()
        if playbackEnabled {
            if isPlaying {
                player.play()
            } else {
                player.pause()
            }
        }
    }

    // MARK: - Export & Save

    func saveCollage() {
        guard !isExporting, !isAddingClips, !clips.isEmpty else { return }
        let segments: [SpinachExportSegment] = clips.compactMap { clip in
            guard let asset = sourceAssets[clip.id] else { return nil }
            return SpinachExportSegment(asset: asset, window: clip.window)
        }
        guard segments.count == clips.count else {
            errorMessage = SpinachExportError.noVideoTrack.localizedDescription
            return
        }

        errorMessage = nil
        savedNoticeVisible = false
        exportProgress = 0
        let shouldIncludeAudio = includeAudio
        let targetAlbum = albumDestination()
        if playbackEnabled {
            player.pause()
            isPlaying = false
        }

        exportTask = Task {
            await performExportAndSave(
                segments: segments,
                includeAudio: shouldIncludeAudio,
                albumTitle: targetAlbum
            )
        }
    }

    private func performExportAndSave(
        segments: [SpinachExportSegment],
        includeAudio: Bool,
        albumTitle: String?
    ) async {
        let scratchDir = URL.temporaryDirectory.appendingPathComponent(
            "turnip-spinach-export-\(UUID().uuidString)", isDirectory: true
        )
        defer {
            try? FileManager.default.removeItem(at: scratchDir)
            exportProgress = nil
            isSavingToPhotos = false
            exportTask = nil
        }
        do {
            let outputURL = try await exportPatch(
                segments,
                includeAudio,
                scratchDir
            ) { fraction in
                Task { @MainActor in
                    if self.exportProgress != nil {
                        self.exportProgress = min(max(fraction, 0), 1)
                    }
                }
            }
            try Task.checkCancellation()
            isSavingToPhotos = true
            _ = try await saveVideoToPhotos(outputURL, albumTitle)
            hasSavedExport = true
            savedNoticeVisible = true
        } catch is CancellationError {
            // User cancelled export.
        } catch let error as SpinachExportError where error == .cancelled {
            // User cancelled export.
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    func cancelExport() {
        exportTask?.cancel()
    }

    // MARK: - Private helpers

    private func applySharedWindowToAllClips() {
        for index in clips.indices {
            clips[index].window = SpinachClip.clampedWindow(
                requestedStart: sharedWindow.startTime,
                requestedEnd: sharedWindow.endTime,
                duration: clips[index].sourceDuration
            )
        }
    }

    private func beginTrimIfNeeded() {
        guard !isTrimming else { return }
        isTrimming = true
        resumePlayingAfterTrim = isPlaying
        if playbackEnabled {
            player.pause()
            isPlaying = false
            loadFocusedClipForScrubbing()
        }
    }

    private func loadFocusedClipForScrubbing() {
        guard let focused = selectedClip, let asset = sourceAssets[focused.id] else { return }
        guard activeTrimAssetID != focused.id else { return }
        activeTrimAssetID = focused.id
        let item = AVPlayerItem(sdrAsset: asset)
        player.replaceCurrentItem(with: item)
        player.isMuted = !includeAudio
    }

    private func scrubFocusedClip(to time: TimeInterval) {
        guard playbackEnabled else { return }
        loadFocusedClipForScrubbing()
        let cmTime = CMTime(seconds: max(0, time), preferredTimescale: 600)
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func rebuildPreview(seekToClipIndex targetIndex: Int, autoPlay: Bool) {
        previewBuildTask?.cancel()
        let currentClips = clips
        let segments: [SpinachExportSegment] = currentClips.compactMap { clip in
            guard let asset = sourceAssets[clip.id] else { return nil }
            return SpinachExportSegment(asset: asset, window: clip.window)
        }
        guard segments.count == currentClips.count, !segments.isEmpty else { return }

        previewBuildTask = Task {
            do {
                let built = try await SpinachExporter.buildComposition(
                    segments: segments,
                    includeAudio: true
                )
                guard !Task.isCancelled else { return }
                let item = AVPlayerItem(sdrAsset: built.composition)
                item.videoComposition = built.videoComposition
                previewClipSnapshot = currentClips
                player.replaceCurrentItem(with: item)
                player.isMuted = !includeAudio

                let offsets = SpinachClip.segmentOffsets(for: currentClips)
                let clampedIndex = min(max(0, targetIndex), currentClips.count - 1)
                let startOffset = offsets[clampedIndex]
                activePlaybackClipIndex = clampedIndex
                playbackTime = currentClips[clampedIndex].window.startTime

                await player.seek(
                    to: CMTime(seconds: startOffset, preferredTimescale: 600),
                    toleranceBefore: .zero,
                    toleranceAfter: .zero
                )
                guard !Task.isCancelled else { return }
                isPlaying = autoPlay
                if autoPlay {
                    player.play()
                }
            } catch is CancellationError {
                // Superseded by a newer rebuild.
            } catch {
                // Keep previous preview if transient rebuild fails.
            }
        }
    }

    private func seekComposition(toClipIndex index: Int) {
        guard !previewClipSnapshot.isEmpty else { return }
        let offsets = SpinachClip.segmentOffsets(for: previewClipSnapshot)
        guard offsets.indices.contains(index) else { return }
        let cmTime = CMTime(seconds: offsets[index], preferredTimescale: 600)
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func installPlayerObservers() {
        if timeObserver == nil {
            let interval = CMTime(value: 1, timescale: 30)
            timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                Task { @MainActor [weak self] in
                    self?.handlePlaybackTick(time.seconds)
                }
            }
        }
        if endObserver == nil {
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                Task { @MainActor [weak self] in
                    guard let self,
                          !self.isTrimming,
                          let item = notification.object as? AVPlayerItem,
                          item === self.player.currentItem
                    else { return }
                    self.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                    if self.isPlaying {
                        self.player.play()
                    }
                }
            }
        }
    }

    private func handlePlaybackTick(_ seconds: TimeInterval) {
        guard !isTrimming, seconds.isFinite, !previewClipSnapshot.isEmpty else { return }
        guard let position = SpinachClip.sourcePosition(
            atCompositionTime: seconds, in: previewClipSnapshot
        ) else { return }
        activePlaybackClipIndex = position.index
        if rangeScope == .single {
            if let selectedIndex = selectedClipIndex, selectedIndex == position.index {
                playbackTime = position.sourceTime
            }
        } else {
            playbackTime = position.sourceTime
        }
    }
}
