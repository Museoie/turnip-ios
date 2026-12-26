import SwiftUI

/// Floating bottom bar shown in Spinach mode on the Gallery tab while one or more videos are
/// selected, or while selected videos are being resolved from Photos/iCloud.
struct SpinachSelectionBar: View {
    let selectedCount: Int
    let canPatch: Bool
    let resolution: SpinachResolutionProgress?
    let onClear: () -> Void
    let onPatch: () -> Void
    let onCancelResolution: () -> Void

    private static let spinachGreen = Color(red: 0.188, green: 0.820, blue: 0.345)

    var body: some View {
        Group {
            if let resolution {
                resolvingContent(resolution)
            } else {
                selectionContent
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .accessibilityIdentifier("spinach-selection-bar")
    }

    private var selectionContent: some View {
        HStack(spacing: 12) {
            Button("Clear", action: onClear)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("spinach-clear-selection")

            Spacer(minLength: 4)

            VStack(spacing: 2) {
                Text(countLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                if !canPatch {
                    Text("Select at least 2 videos")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)

            Spacer(minLength: 4)

            Button(action: onPatch) {
                Text("Patch")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(canPatch ? .black : .secondary)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 40)
                    .background(
                        canPatch ? Self.spinachGreen : Color.white.opacity(0.12),
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canPatch)
            .accessibilityIdentifier("spinach-patch-button")
        }
    }

    private func resolvingContent(_ progress: SpinachResolutionProgress) -> some View {
        HStack(spacing: 12) {
            ProgressView()
                .tint(.white)
            VStack(alignment: .leading, spacing: 4) {
                Text(progress.statusTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                if let fraction = progress.downloadProgress {
                    ProgressView(value: fraction)
                        .tint(Self.spinachGreen)
                }
            }
            Spacer(minLength: 4)
            Button("Cancel", role: .cancel, action: onCancelResolution)
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
                .accessibilityIdentifier("spinach-cancel-resolution")
        }
    }

    private var countLabel: String {
        selectedCount == 1
            ? String(localized: "1 video selected")
            : String(localized: "\(selectedCount) videos selected")
    }
}
