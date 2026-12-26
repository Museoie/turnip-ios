import Foundation
import SwiftUI

/// Range trim bar used by the Spinach editor for both individual-clip trimming and shared
/// all-clips trimming. Reuses `TrimWindowFrameShape`, `TrimHandleGlyphView`, `TrimPlayheadView`,
/// and `ScrubCalculator` so precision vertical scrubbing matches Turnip's clip editor.
struct SpinachTrimSlider: View {
    let range: ClosedRange<TimeInterval>
    let window: TrickWindow
    let playbackTime: TimeInterval?
    let centerLabel: String
    let accentColor: Color
    let isTrimming: Bool
    let onTrimStart: (TimeInterval) -> TimeInterval
    let onTrimEnd: (TimeInterval) -> TimeInterval
    let onFinishTrim: () -> Void

    @GestureState private var drag: TimelineDrag?
    @State private var dragStartTime: TimeInterval?
    @State private var dragStartTranslation: CGSize?

    private enum ActiveHandle {
        case start, end
    }

    private struct TimelineDrag {
        let handle: ActiveHandle
        let range: ClosedRange<TimeInterval>
        let width: CGFloat
    }

    private static let rowHeight: CGFloat = TrimPlayheadView.size.height
    private static let touchOutset: CGFloat = 4
    private static let trackHeight: CGFloat = 26
    private static let trackCornerRadius: CGFloat = 4
    private static let frameHeight: CGFloat = 32
    private static let capWidth = TrimWindowFrameShape.capWidth

    var body: some View {
        let drawRange = drag?.range ?? range
        VStack(spacing: 4) {
            timeline(range: drawRange)
            HStack {
                Text(ClipDurationFormatter.string(from: window.startTime))
                    .monospacedDigit()
                Spacer()
                Text(centerLabel)
                    .monospacedDigit()
                Spacer()
                Text(ClipDurationFormatter.string(from: window.endTime))
                    .monospacedDigit()
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(trimRangeLabel)
        }
    }

    private func timeline(range: ClosedRange<TimeInterval>) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let startX = position(of: window.startTime, in: range, width: width)
            let endX = position(of: window.endTime, in: range, width: width)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: Self.trackCornerRadius)
                    .fill(Color(.systemGray3))
                    .frame(height: Self.trackHeight)
                TrimWindowFrameShape()
                    .fill(accentColor, style: FillStyle(eoFill: true))
                    .frame(width: max(endX - startX, 0) + 2 * Self.capWidth, height: Self.frameHeight)
                    .offset(x: startX - Self.capWidth)
                handle(.start, at: window.startTime, in: range, width: width)
                handle(.end, at: window.endTime, in: range, width: width)
                if let playbackTime {
                    let clampedTime = min(max(playbackTime, range.lowerBound), range.upperBound)
                    TrimPlayheadView()
                        .offset(
                            x: position(of: clampedTime, in: range, width: width)
                                - TrimPlayheadView.size.width / 2
                        )
                        .allowsHitTesting(false)
                }
            }
            .frame(height: Self.rowHeight)
            .touchTarget(insetBy: Self.touchOutset, axes: .vertical)
            .gesture(timelineGesture(range: range, viewportSize: proxy.size))
        }
        .frame(height: Self.rowHeight)
        .onChange(of: drag != nil) { isDragging in
            if !isDragging {
                dragStartTime = nil
                dragStartTranslation = nil
                if isTrimming {
                    onFinishTrim()
                }
            }
        }
    }

    private func timelineGesture(range: ClosedRange<TimeInterval>, viewportSize: CGSize) -> some Gesture {
        let width = viewportSize.width
        let scrubViewport = CGSize(width: width - 2 * Self.capWidth, height: viewportSize.height)
        return DragGesture()
            .updating($drag) { value, state, _ in
                if state == nil {
                    let touched = self.time(at: value.location.x, in: range, width: width)
                    state = TimelineDrag(
                        handle: nearestHandle(to: touched), range: range, width: width
                    )
                }
            }
            .onChanged { value in
                guard let drag else { return }
                guard let dragStartTime else {
                    let touched = self.time(at: value.location.x, in: drag.range, width: drag.width)
                    // Capture the clamped post-jump handle time directly rather than reading the
                    // struct's `window`, which still holds the pre-jump value until SwiftUI re-renders.
                    dragStartTime = apply(touched, to: drag.handle)
                    dragStartTranslation = value.translation
                    return
                }
                let origin = dragStartTranslation ?? .zero
                let translationSinceJump = CGSize(
                    width: value.translation.width - origin.width,
                    height: value.translation.height - origin.height
                )
                let result = ScrubCalculator.calculate(
                    translation: translationSinceJump, viewportSize: scrubViewport
                )
                let rangeSpan = drag.range.upperBound - drag.range.lowerBound
                let newTime = dragStartTime + result.timelineDelta / 2 * rangeSpan
                _ = apply(newTime, to: drag.handle)
            }
            .onEnded { _ in
                dragStartTime = nil
                dragStartTranslation = nil
                onFinishTrim()
            }
    }

    @discardableResult
    private func apply(_ time: TimeInterval, to handle: ActiveHandle) -> TimeInterval {
        switch handle {
        case .start: return onTrimStart(time)
        case .end: return onTrimEnd(time)
        }
    }

    private func nearestHandle(to time: TimeInterval) -> ActiveHandle {
        abs(time - window.startTime) <= abs(time - window.endTime) ? .start : .end
    }

    private var trimRangeLabel: String {
        let start = ClipDurationFormatter.accessibilityString(from: window.startTime)
        let end = ClipDurationFormatter.accessibilityString(from: window.endTime)
        return String(localized: "Trim range \(start) to \(end)")
    }

    private func handle(
        _ which: ActiveHandle,
        at time: TimeInterval,
        in range: ClosedRange<TimeInterval>,
        width: CGFloat
    ) -> some View {
        let capCenter = position(of: time, in: range, width: width)
            + (which == .start ? -Self.capWidth : Self.capWidth) / 2
        return TrimHandleGlyphView(direction: which == .start ? .leading : .trailing)
            .frame(width: 44, height: Self.rowHeight)
            .touchTarget(insetBy: Self.touchOutset, axes: .vertical)
            .offset(x: capCenter - 22)
            .accessibilityLabel(
                which == .start ? String(localized: "Trim start") : String(localized: "Trim end")
            )
            .accessibilityValue(ClipDurationFormatter.accessibilityString(from: time))
            .accessibilityIdentifier(
                which == .start ? "spinach-trim-start-handle" : "spinach-trim-end-handle"
            )
            .accessibilityAdjustableAction { direction in
                apply(time + (direction == .increment ? 0.1 : -0.1), to: which)
                onFinishTrim()
            }
    }

    private func position(
        of time: TimeInterval, in range: ClosedRange<TimeInterval>, width: CGFloat
    ) -> CGFloat {
        let span = range.upperBound - range.lowerBound
        let usable = width - 2 * Self.capWidth
        guard span > 0, usable > 0 else { return Self.capWidth }
        let clamped = min(max(time, range.lowerBound), range.upperBound)
        return Self.capWidth + CGFloat((clamped - range.lowerBound) / span) * usable
    }

    private func time(
        at x: CGFloat, in range: ClosedRange<TimeInterval>, width: CGFloat
    ) -> TimeInterval {
        let span = range.upperBound - range.lowerBound
        let usable = width - 2 * Self.capWidth
        guard usable > 0 else { return range.lowerBound }
        let fraction = Double((x - Self.capWidth) / usable)
        return range.lowerBound + fraction * span
    }
}
