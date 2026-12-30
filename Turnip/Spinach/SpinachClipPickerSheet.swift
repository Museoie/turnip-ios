import Photos
import SwiftUI

/// Multi-select video picker presented from `SpinachView` so users can append one or more clips
/// from the gallery to an in-progress Spinach montage without leaving the editor.
struct SpinachClipPickerSheet: View {
    @ObservedObject var libraryViewModel: VideoLibraryViewModel
    let onAdd: (_ identifiers: [String], _ thumbnails: [String: UIImage]) -> Void
    let onCancel: () -> Void

    @State private var selectedIdentifiers: [String] = []
    @State private var pickedThumbnails: [String: UIImage] = [:]

    private static let spinachGreen = Color(red: 0.188, green: 0.820, blue: 0.345)

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(Color.white.opacity(0.08))
            content
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task {
            if !libraryViewModel.hasLoaded {
                await libraryViewModel.start()
            }
        }
        .accessibilityIdentifier("spinach-clip-picker-sheet")
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            Button("Cancel", action: onCancel)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .accessibilityIdentifier("spinach-picker-cancel")

            Spacer()

            Text("Add Clips")
                .font(.headline)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)

            Spacer()

            Button {
                onAdd(selectedIdentifiers, pickedThumbnails)
            } label: {
                Text(addButtonTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selectedIdentifiers.isEmpty ? Color.secondary : Color.black)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 36)
                    .background(
                        selectedIdentifiers.isEmpty
                            ? Color.white.opacity(0.12)
                            : Self.spinachGreen,
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .disabled(selectedIdentifiers.isEmpty)
            .accessibilityIdentifier("spinach-picker-add")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var addButtonTitle: String {
        selectedIdentifiers.isEmpty
            ? String(localized: "Add")
            : String(localized: "Add (\(selectedIdentifiers.count))")
    }

    @ViewBuilder
    private var content: some View {
        if !libraryViewModel.hasLoaded {
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if libraryViewModel.videos.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "video.slash")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                Text("No Videos Available")
                    .font(.headline)
                    .foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { geometry in
                let columns = GalleryGrid.columns(forWidth: geometry.size.width)
                ScrollView {
                    LazyVGrid(columns: columns, spacing: GalleryGrid.spacing) {
                        ForEach(
                            Array(libraryViewModel.videos.enumerated()), id: \.element.localIdentifier
                        ) { index, asset in
                            pickerTile(for: asset, index: index)
                        }
                    }
                    .padding(.vertical, GalleryGrid.spacing)
                }
            }
        }
    }

    private func pickerTile(for asset: PHAsset, index: Int) -> some View {
        let identifier = asset.localIdentifier
        let order = selectedIdentifiers.firstIndex(of: identifier).map { $0 + 1 }
        return Button {
            toggleSelection(identifier)
        } label: {
            VideoTileView(
                asset: asset,
                thumbnails: libraryViewModel.thumbnails,
                revision: libraryViewModel.thumbnails.revision(for: asset),
                isResolving: false,
                downloadProgress: nil,
                onImageLoaded: { image in
                    if let image {
                        pickedThumbnails[identifier] = image
                    }
                },
                showsSelectionBadge: true,
                selectionOrder: order
            )
        }
        .buttonStyle(.plain)
        .onAppear { libraryViewModel.tileAppeared(at: index) }
    }

    private func toggleSelection(_ identifier: String) {
        if let index = selectedIdentifiers.firstIndex(of: identifier) {
            selectedIdentifiers.remove(at: index)
        } else {
            selectedIdentifiers.append(identifier)
        }
    }
}
