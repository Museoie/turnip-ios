import CoreGraphics
import CoreVideo
import Foundation

/// One person box returned by `RTMDet-nano` in upright source-frame pixels.
struct RTMDetDetection: Equatable, Sendable {
    let box: CGRect
    let score: Float
}

/// Preprocessing and pre-NMS decoding for `rtmdet_nano_person_fp16.tflite`
/// (exported by `turnip-ml/PoseModels/export/export_tflite.py`).
///
/// Pure geometry and tensor math so it can be unit-tested without the `.tflite` artifact.
enum RTMDetDecoder {
    static let inputSize = 320
    static let padValue: UInt8 = 114
    static let anchorCount = 2100
    static let expectedInputShape = [1, inputSize, inputSize, 3]
    static let expectedBoxesShape = [1, anchorCount, 4]
    static let expectedScoresShape = [1, anchorCount, 1]

    /// ImageNet BGR mean/std used by OpenMMLab `RTMDet-nano` (`PoseModels/spike/pose_engines.py`).
    static let meanBGR: [Float] = [103.53, 116.28, 123.675]
    static let stdBGR: [Float] = [57.375, 57.12, 58.395]

    static let defaultScoreThreshold: Float = 0.3
    static let nmsIoUThreshold: Float = 0.45
    /// Suppresses nested sub-boxes (for example, a torso or leg crop inside a full-body box)
    /// when both containment and `nmsContainmentMinIoU` are exceeded; the IoU floor keeps small
    /// background bystanders occluded by a foreground athlete.
    static let nmsContainmentThreshold: Float = 0.75
    static let nmsContainmentMinIoU: Float = 0.15
    static let maxPeople = DetectedPerson.maximumCount

    /// Uniform scale for top-left letterbox into a `size × size` square.
    static func topLeftLetterboxRatio(sourceWidth: CGFloat, sourceHeight: CGFloat, size: Int = inputSize) -> CGFloat {
        guard sourceWidth > 0, sourceHeight > 0 else { return 1 }
        return min(CGFloat(size) / sourceWidth, CGFloat(size) / sourceHeight)
    }

    /// Packs a `320 × 320` 32BGRA buffer into normalized NHWC float32 **BGR** bytes for `RTMDet-nano`.
    static func packNormalizedBGR(from pixelBuffer: CVPixelBuffer) throws -> Data {
        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard pixelFormat == kCVPixelFormatType_32BGRA else {
            throw PoseError.inferenceFailed("RTMDet packing wants 32BGRA, got \(pixelFormat)")
        }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width == inputSize, height == inputSize else {
            throw PoseError.inferenceFailed(
                "RTMDet buffer is \(width)x\(height), expected \(inputSize)x\(inputSize)")
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw PoseError.inferenceFailed("Failed to access RTMDet pixel buffer")
        }

        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let bgra = baseAddress.assumingMemoryBound(to: UInt8.self)
        var floats = [Float](repeating: 0, count: inputSize * inputSize * 3)
        let invStdB = 1.0 / stdBGR[0]
        let invStdG = 1.0 / stdBGR[1]
        let invStdR = 1.0 / stdBGR[2]

        for row in 0..<inputSize {
            let rowStart = row * bytesPerRow
            for col in 0..<inputSize {
                let pixel = rowStart + col * 4
                let out = (row * inputSize + col) * 3
                floats[out] = (Float(bgra[pixel]) - meanBGR[0]) * invStdB
                floats[out + 1] = (Float(bgra[pixel + 1]) - meanBGR[1]) * invStdG
                floats[out + 2] = (Float(bgra[pixel + 2]) - meanBGR[2]) * invStdR
            }
        }
        return floats.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Filters pre-NMS `[1, 2100, 4]` xyxy boxes and `[1, 2100, 1]` sigmoid scores, runs greedy
    /// NMS (with nested-box containment suppression), caps at `maxPeople`, and un-letterboxes
    /// boxes back to upright source-frame pixels.
    static func decode(
        boxes: [Float],
        scores: [Float],
        letterboxRatio: CGFloat,
        scoreThreshold: Float = defaultScoreThreshold,
        iouThreshold: Float = nmsIoUThreshold,
        containmentThreshold: Float = nmsContainmentThreshold,
        containmentMinIoU: Float = nmsContainmentMinIoU,
        maxPeople: Int = maxPeople
    ) throws -> [RTMDetDetection] {
        guard boxes.count == scores.count * 4 else {
            throw PoseError.inferenceFailed(
                "RTMDet boxes count \(boxes.count) does not match \(scores.count) scores")
        }
        guard letterboxRatio > 0 else {
            throw PoseError.inferenceFailed("RTMDet letterboxRatio must be positive")
        }

        var candidates: [RTMDetDetection] = []
        candidates.reserveCapacity(16)
        let invRatio = 1.0 / letterboxRatio
        for index in 0..<scores.count {
            let score = scores[index]
            guard score >= scoreThreshold else { continue }
            let base = index * 4
            let minX = CGFloat(boxes[base]) * invRatio
            let minY = CGFloat(boxes[base + 1]) * invRatio
            let maxX = CGFloat(boxes[base + 2]) * invRatio
            let maxY = CGFloat(boxes[base + 3]) * invRatio
            guard maxX > minX, maxY > minY else { continue }
            candidates.append(RTMDetDetection(
                box: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY),
                score: score))
        }

        candidates.sort { $0.score > $1.score }
        var kept: [RTMDetDetection] = []
        kept.reserveCapacity(min(maxPeople, candidates.count))
        for candidate in candidates {
            if kept.count >= maxPeople { break }
            let suppressed = kept.contains { existing in
                let boxIoU = iou(existing.box, candidate.box)
                if boxIoU > iouThreshold { return true }
                return boxIoU > containmentMinIoU
                    && containment(existing.box, candidate.box) > containmentThreshold
            }
            if !suppressed {
                kept.append(candidate)
            }
        }
        return kept
    }

    static func iou(_ first: CGRect, _ second: CGRect) -> Float {
        let inter = first.intersection(second)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return 0 }
        let interArea = inter.width * inter.height
        let unionArea = first.width * first.height + second.width * second.height - interArea
        return unionArea > 0 ? Float(interArea / unionArea) : 0
    }

    /// Intersection over the smaller box's area (`inter / min(area1, area2)`).
    static func containment(_ first: CGRect, _ second: CGRect) -> Float {
        let inter = first.intersection(second)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return 0 }
        let interArea = inter.width * inter.height
        let minArea = min(first.width * first.height, second.width * second.height)
        return minArea > 0 ? Float(interArea / minArea) : 0
    }
}
