import AVFoundation
import SwiftUI

/// Full-screen Spinach patch editor: live stitched montage preview, clip sequence strip with
/// reordering, single-clip vs all-clips range trimming, audio toggle, and export to Photos.
struct SpinachView: View {
    @StateObject private var viewModel: SpinachViewModel
    @ObservedObject var libraryViewModel: VideoLibraryViewModel
    let onDismiss: (_ saved: Bool) -> Void

    @State private var cachedThumbnails: [String: UIImage]
    @State private var generatedThumbnails: [UUID: UIImage] = [:]
    @State private var showsAddClipPicker = false
    @State private var pickerDidAddClips = false
    @State private var didDismiss = false

    private static let spinachGreen = Color(red: 0.188, green: 0.820, blue: 0.345)

    init(
        session: SpinachSession,
        libraryViewModel: VideoLibraryViewModel,
        initialThumbnails: [String: UIImage],
        onDismiss: @escaping (_ saved: Bool) -> Void
    ) {
        _viewModel = StateObject(wrappedValue: SpinachViewModel(session: session))
        self.libraryViewModel = libraryViewModel
        _cachedThumbnails = State(initialValue: initialThumbnails)
        self.onDismiss = onDismiss
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                previewStage
                editorPanel
            }
        }
        .errorAlert("Couldn't Save Video", message: $viewModel.errorMessage)
        .errorAlert("Couldn't Add Clips", message: $viewModel.addClipsErrorMessage)
        .sheet(isPresented: $showsAddClipPicker, onDismiss: handlePickerDismissed) {
            SpinachClipPickerSheet(
                libraryViewModel: libraryViewModel,
                onAdd: handlePickedClips,
                onCancel: { showsAddClipPicker = false }
            )
        }
        .onChange(of: viewModel.hasSavedExport) { saved in
            if saved {
                dismissEditor(saved: true)
            }
        }
        .onAppear {
            viewModel.start()
        }
        .onDisappear {
            viewModel.stop()
        }
        .task(id: viewModel.clips.map(\.id)) {
            await loadMissingThumbnails()
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack {
            ScrimIconButton(
                systemImage: "xmark",
                accessibilityLabel: "Close",
                action: { dismissEditor(saved: viewModel.hasSavedExport) }
            )
            .accessibilityIdentifier("spinach-close-button")

            Spacer()

            Text(viewModel.summaryLabel)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.1), in: Capsule())
                .accessibilityIdentifier("spinach-summary-pill")

            Spacer()

            ScrimIconButton(
                systemImage: viewModel.includeAudio ? "speaker.wave.2.fill" : "speaker.slash.fill",
                accessibilityLabel: viewModel.includeAudio ? "Mute audio" : "Include audio",
                tint: viewModel.includeAudio ? nil : Color.red.opacity(0.7),
                action: viewModel.toggleAudio
            )
            .accessibilityIdentifier("spinach-audio-toggle")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Video Preview Stage

    private var previewStage: some View {
        ZStack {
            BareVideoPlayerView(player: viewModel.player, videoGravity: .resizeAspect)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard !viewModel.isExporting && !viewModel.isAddingClips else { return }
                    viewModel.togglePlayPause()
                }
                .accessibilityLabel(viewModel.isPlaying ? "Pause preview" : "Play preview")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("spinach-preview-surface")

            if !viewModel.isPlaying && !viewModel.isTrimming && !viewModel.isExporting && !viewModel.isAddingClips {
                Image(systemName: "play.fill")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(18)
                    .background(Color.black.opacity(0.55), in: Circle())
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomLeading) {
            if !viewModel.clips.isEmpty {
                let active = min(viewModel.activePlaybackClipIndex + 1, viewModel.clips.count)
                Text("Clip \(active) of \(viewModel.clips.count)")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.6), in: Capsule())
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Bottom Editor Panel

    private var editorPanel: some View {
        VStack(spacing: 14) {
            clipStrip
            scopeAndActionsRow
            trimSection
            bottomActionSection
        }
        .padding(.top, 12)
        .background(Color(.secondarySystemBackground))
    }

    private var clipStrip: some View {
        ScrollViewReader { scrollProxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(viewModel.clips.enumerated()), id: \.element.id) { index, clip in
                        clipThumbnailCard(clip: clip, index: index)
                            .id(clip.id)
                    }
                    addClipCard
                }
                .padding(.horizontal, 16)
            }
            .onChange(of: viewModel.clips.count) { _ in
                if let selectedID = viewModel.selectedClipID {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        scrollProxy.scrollTo(selectedID, anchor: .center)
                    }
                }
            }
        }
        .accessibilityIdentifier("spinach-clip-strip")
    }

    private var addClipCard: some View {
        let enabled = viewModel.canAddClips
        return Button {
            pickerDidAddClips = false
            viewModel.pauseForPicker()
            showsAddClipPicker = true
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "plus")
                    .font(.title3.weight(.semibold))
                Text("Add")
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(enabled ? Self.spinachGreen : Color.white.opacity(0.3))
            .frame(width: 64, height: 64)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        enabled ? Self.spinachGreen.opacity(0.55) : Color.white.opacity(0.16),
                        style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel("Add clips")
        .accessibilityIdentifier("spinach-add-clip-button")
    }

    private func clipThumbnailCard(clip: SpinachClip, index: Int) -> some View {
        let isSelected = clip.id == viewModel.selectedClipID
        let isPlayingThis = index == viewModel.activePlaybackClipIndex && !viewModel.isTrimming
        let thumbnail = generatedThumbnails[clip.id] ?? cachedThumbnails[clip.assetIdentifier]
        let borderColor: Color = isSelected
            ? Self.spinachGreen
            : (isPlayingThis ? Color.white.opacity(0.65) : Color.clear)
        return Button {
            viewModel.selectClip(clip.id)
        } label: {
            ZStack {
                Color(.tertiarySystemBackground)
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(width: 64, height: 64)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .topLeading) { clipIndexBadge(index: index, isSelected: isSelected) }
            .overlay(alignment: .bottomTrailing) { clipDurationBadge(duration: clip.trimmedDuration) }
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: isSelected ? 2.5 : 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            String(
                localized: "Clip \(index + 1), \(ClipDurationFormatter.accessibilityString(from: clip.trimmedDuration))"
            )
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("spinach-clip-card-\(index)")
    }

    private func clipIndexBadge(index: Int, isSelected: Bool) -> some View {
        Text("\(index + 1)")
            .font(.caption2.weight(.bold))
            .monospacedDigit()
            .foregroundStyle(isSelected ? .black : .white)
            .frame(width: 18, height: 18)
            .background(isSelected ? Self.spinachGreen : Color.black.opacity(0.65), in: Circle())
            .padding(4)
    }

    private func clipDurationBadge(duration: TimeInterval) -> some View {
        Text(ClipDurationFormatter.string(from: duration))
            .font(.system(size: 10, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(Color.black.opacity(0.65), in: Capsule())
            .padding(3)
    }

    private var scopeAndActionsRow: some View {
        HStack(spacing: 10) {
            scopeToggle
            Spacer(minLength: 4)
            clipOrderControls
        }
        .padding(.horizontal, 16)
    }

    private var scopeToggle: some View {
        let clipLabel: String = {
            if let index = viewModel.selectedClipIndex {
                return String(localized: "Clip \(index + 1)")
            }
            return String(localized: "Clip")
        }()
        return HStack(spacing: 2) {
            scopeChip(title: clipLabel, scope: .single, identifier: "spinach-scope-single")
            scopeChip(title: String(localized: "All Clips"), scope: .all, identifier: "spinach-scope-all")
        }
        .padding(3)
        .background(Color.black.opacity(0.35), in: Capsule())
        .disabled(viewModel.isExporting || viewModel.isAddingClips)
        .opacity((viewModel.isExporting || viewModel.isAddingClips) ? 0.5 : 1)
        .accessibilityIdentifier("spinach-range-scope")
    }

    private func scopeChip(title: String, scope: SpinachRangeScope, identifier: String) -> some View {
        let isSelected = viewModel.rangeScope == scope
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                viewModel.setRangeScope(scope)
            }
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isSelected ? .black : .white)
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(isSelected ? Self.spinachGreen : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private var clipOrderControls: some View {
        HStack(spacing: 6) {
            compactIconButton(
                systemImage: "chevron.left",
                label: "Move clip earlier",
                enabled: viewModel.canMoveSelectedClipLeft,
                identifier: "spinach-move-left"
            ) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    viewModel.moveSelectedClip(by: -1)
                }
            }
            compactIconButton(
                systemImage: "chevron.right",
                label: "Move clip later",
                enabled: viewModel.canMoveSelectedClipRight,
                identifier: "spinach-move-right"
            ) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    viewModel.moveSelectedClip(by: 1)
                }
            }
            compactIconButton(
                systemImage: "arrow.counterclockwise",
                label: "Reset trim range",
                enabled: !viewModel.isExporting && !viewModel.isAddingClips,
                identifier: "spinach-reset-range"
            ) {
                viewModel.resetRange()
            }
            if let selectedID = viewModel.selectedClipID {
                compactIconButton(
                    systemImage: "trash",
                    label: "Remove clip",
                    enabled: viewModel.canRemoveSelectedClip,
                    tint: .red,
                    identifier: "spinach-remove-clip"
                ) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        viewModel.removeClip(selectedID)
                    }
                }
            }
        }
    }

    private func compactIconButton(
        systemImage: String,
        label: LocalizedStringKey,
        enabled: Bool,
        tint: Color = .white,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(enabled ? tint : Color.white.opacity(0.28))
                .frame(width: 34, height: 34)
                .background(Color.white.opacity(0.08), in: Circle())
                .frame(minWidth: 38, minHeight: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private var trimSection: some View {
        let isBusy = viewModel.isExporting || viewModel.isAddingClips
        return VStack(spacing: 4) {
            SpinachTrimSlider(
                range: viewModel.activeTimelineRange,
                window: viewModel.activeWindow,
                playbackTime: viewModel.playbackTime,
                centerLabel: trimCenterLabel,
                accentColor: Self.spinachGreen,
                isTrimming: viewModel.isTrimming,
                onTrimStart: viewModel.trimStart(to:),
                onTrimEnd: viewModel.trimEnd(to:),
                onFinishTrim: viewModel.finishTrim
            )
            if viewModel.sharedWindowClampsShorterClips {
                Text("Shorter clips clamp to their length.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 16)
        .disabled(isBusy)
        .allowsHitTesting(!isBusy)
        .opacity(isBusy ? 0.5 : 1)
    }

    private var trimCenterLabel: String {
        switch viewModel.rangeScope {
        case .single:
            let duration = viewModel.selectedClip?.trimmedDuration ?? 0
            return ClipDurationFormatter.string(from: duration)
        case .all:
            let windowLen = max(0, viewModel.sharedWindow.endTime - viewModel.sharedWindow.startTime)
            return String(localized: "All · \(ClipDurationFormatter.string(from: windowLen))")
        }
    }

    @ViewBuilder
    private var bottomActionSection: some View {
        if let progress = viewModel.exportProgress {
            exportProgressSection(progress: progress)
        } else if let resolution = viewModel.addClipsResolution {
            addingClipsProgressSection(resolution: resolution)
        } else {
            PrimaryActionBar("Save Video", isEnabled: !viewModel.clips.isEmpty) {
                viewModel.saveCollage()
            }
            .tint(Self.spinachGreen)
            .accessibilityIdentifier("spinach-save-button")
        }
    }

    private func exportProgressSection(progress: Double) -> some View {
        VStack(spacing: 10) {
            HStack {
                Text(viewModel.isSavingToPhotos ? "Saving to Photos…" : "Exporting video…")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                Spacer()
                if !viewModel.isSavingToPhotos {
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            ProgressView(value: viewModel.isSavingToPhotos ? 1.0 : progress)
                .tint(Self.spinachGreen)
            Button("Cancel", role: .cancel, action: viewModel.cancelExport)
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 40)
                .accessibilityIdentifier("spinach-cancel-export")
        }
        .padding()
        .background(.thinMaterial)
    }

    private func addingClipsProgressSection(resolution: SpinachResolutionProgress) -> some View {
        HStack(spacing: 12) {
            ProgressView()
                .tint(.white)
            VStack(alignment: .leading, spacing: 4) {
                Text(resolution.statusTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                if let fraction = resolution.downloadProgress {
                    ProgressView(value: fraction)
                        .tint(Self.spinachGreen)
                }
            }
            Spacer(minLength: 4)
            Button("Cancel", role: .cancel, action: viewModel.cancelAddClips)
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
                .accessibilityIdentifier("spinach-cancel-add-clips")
        }
        .padding()
        .background(.thinMaterial)
    }

    // MARK: - Picker & Dismissal

    private func handlePickedClips(identifiers: [String], thumbnails: [String: UIImage]) {
        for (identifier, image) in thumbnails {
            cachedThumbnails[identifier] = image
        }
        pickerDidAddClips = true
        showsAddClipPicker = false
        viewModel.addClips(identifiers: identifiers) { ids, onProgress in
            try await libraryViewModel.resolveSpinachClips(identifiers: ids, onProgress: onProgress)
        }
    }

    private func handlePickerDismissed() {
        if !pickerDidAddClips {
            viewModel.resumeAfterPickerCancelled()
        }
        pickerDidAddClips = false
    }

    private func dismissEditor(saved: Bool) {
        guard !didDismiss else { return }
        didDismiss = true
        viewModel.cancelExport()
        viewModel.cancelAddClips()
        viewModel.cleanupAddedTemporaryExports()
        onDismiss(saved)
    }

    // MARK: - Thumbnails

    private func loadMissingThumbnails() async {
        for clip in viewModel.clips {
            if cachedThumbnails[clip.assetIdentifier] != nil || generatedThumbnails[clip.id] != nil {
                continue
            }
            guard let asset = viewModel.sourceAsset(for: clip.id) else { continue }
            if let cgImage = await TakePoster.image(
                of: asset, maxPixelSize: CGSize(width: 200, height: 200)
            ) {
                generatedThumbnails[clip.id] = UIImage(cgImage: cgImage)
            }
        }
    }
}
