import CoreGraphics
import CoreVideo
import Foundation

/// Aspect-fitted person crop box in upright source-frame pixels (top-left origin).
struct PersonCropGeometry: Equatable, Sendable {
    let center: CGPoint
    let scale: CGSize
}

/// Crop geometry, RGB normalization, and SimCC decoding for `rtmpose_t_256x192_fp16.tflite`
/// (mirroring `turnip-ml/PoseModels/spike/pose_engines.py`).
enum SimCCDecoder {
    static let inputWidth = 192
    static let inputHeight = 256
    static let splitRatio: Float = 2.0
    static let cropPadding: CGFloat = 1.25
    static let keypointCount = PoseKeypoint.names.count
    static let simccXBins = inputWidth * Int(splitRatio)
    static let simccYBins = inputHeight * Int(splitRatio)

    static let expectedInputShape = [1, inputHeight, inputWidth, 3]
    static let expectedSimCCXShape = [1, keypointCount, simccXBins]
    static let expectedSimCCYShape = [1, keypointCount, simccYBins]

    /// ImageNet RGB mean/std used by OpenMMLab `RTMPose` (`PoseModels/spike/pose_engines.py`).
    static let meanRGB: (Float, Float, Float) = (123.675, 116.28, 103.53)
    static let stdRGB: (Float, Float, Float) = (58.395, 57.12, 57.375)

    /// Grows `box` by `padding` and expands the narrower side to match the model's `width / height`
    /// aspect ratio (`mmpose` `TopDownGetBboxCenterScale` + `TopDownAffine`).
    static func boxToCenterScale(
        _ box: CGRect,
        aspectWidthOverHeight: CGFloat = CGFloat(inputWidth) / CGFloat(inputHeight),
        padding: CGFloat = cropPadding
    ) -> PersonCropGeometry {
        let center = CGPoint(x: box.midX, y: box.midY)
        var width = max(box.width * padding, 1)
        var height = max(box.height * padding, 1)
        if width > height * aspectWidthOverHeight {
            height = width / aspectWidthOverHeight
        } else {
            width = height * aspectWidthOverHeight
        }
        return PersonCropGeometry(center: center, scale: CGSize(width: width, height: height))
    }

    /// Maps a point in model-input pixels (`0..<inputWidth`, `0..<inputHeight`) back to upright
    /// source-frame pixels (`pose_engines.input_to_frame`).
    static func inputToFrame(
        _ point: CGPoint,
        geometry: PersonCropGeometry,
        inputWidth: Int = inputWidth,
        inputHeight: Int = inputHeight
    ) -> CGPoint {
        let xCoord = point.x / CGFloat(inputWidth) * geometry.scale.width
            + geometry.center.x - geometry.scale.width / 2
        let yCoord = point.y / CGFloat(inputHeight) * geometry.scale.height
            + geometry.center.y - geometry.scale.height / 2
        return CGPoint(x: xCoord, y: yCoord)
    }

    /// Packs a `192 × 256` 32BGRA buffer into normalized NHWC float32 **RGB** bytes for `RTMPose`.
    static func packNormalizedRGB(from pixelBuffer: CVPixelBuffer) throws -> Data {
        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard pixelFormat == kCVPixelFormatType_32BGRA else {
            throw PoseError.inferenceFailed("RTMPose packing wants 32BGRA, got \(pixelFormat)")
        }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width == inputWidth, height == inputHeight else {
            throw PoseError.inferenceFailed(
                "RTMPose buffer is \(width)x\(height), expected \(inputWidth)x\(inputHeight)")
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw PoseError.inferenceFailed("Failed to access RTMPose pixel buffer")
        }

        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let bgra = baseAddress.assumingMemoryBound(to: UInt8.self)
        var floats = [Float](repeating: 0, count: inputWidth * inputHeight * 3)
        let invStdR = 1.0 / stdRGB.0
        let invStdG = 1.0 / stdRGB.1
        let invStdB = 1.0 / stdRGB.2

        for row in 0..<inputHeight {
            let rowStart = row * bytesPerRow
            for col in 0..<inputWidth {
                let pixel = rowStart + col * 4
                let out = (row * inputWidth + col) * 3
                floats[out] = (Float(bgra[pixel + 2]) - meanRGB.0) * invStdR
                floats[out + 1] = (Float(bgra[pixel + 1]) - meanRGB.1) * invStdG
                floats[out + 2] = (Float(bgra[pixel]) - meanRGB.2) * invStdB
            }
        }
        return floats.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Decodes flattened `simcc_x` (`[1, 17, 384]`) and `simcc_y` (`[1, 17, 512]`) logits into
    /// frame-normalized `[PoseKeypoint]` in COCO-17 order.
    static func decode(
        simccX: [Float],
        simccY: [Float],
        geometry: PersonCropGeometry,
        frameSize: CGSize,
        calibration: PoseScoreCalibration? = nil
    ) throws -> [PoseKeypoint] {
        guard simccX.count == keypointCount * simccXBins else {
            throw PoseError.inferenceFailed(
                "Expected \(keypointCount * simccXBins) simcc_x values, got \(simccX.count)")
        }
        guard simccY.count == keypointCount * simccYBins else {
            throw PoseError.inferenceFailed(
                "Expected \(keypointCount * simccYBins) simcc_y values, got \(simccY.count)")
        }
        guard frameSize.width > 0, frameSize.height > 0 else {
            throw PoseError.inferenceFailed("Frame size must be positive")
        }

        return PoseKeypoint.names.enumerated().map { index, name in
            let xOffset = index * simccXBins
            let yOffset = index * simccYBins
            let (xBin, xPeak) = argmax(simccX, offset: xOffset, count: simccXBins)
            let (yBin, yPeak) = argmax(simccY, offset: yOffset, count: simccYBins)
            let inputPoint = CGPoint(
                x: CGFloat(Float(xBin) / splitRatio),
                y: CGFloat(Float(yBin) / splitRatio))
            let framePoint = inputToFrame(inputPoint, geometry: geometry)
            let rawScore = 0.5 * (xPeak + yPeak)
            let confidence = calibration?.calibrate(score: rawScore, forJoint: name) ?? rawScore
            return PoseKeypoint(
                name: name,
                y: Float(framePoint.y / frameSize.height),
                x: Float(framePoint.x / frameSize.width),
                confidence: confidence)
        }
    }

    private static func argmax(_ values: [Float], offset: Int, count: Int) -> (index: Int, value: Float) {
        var bestIndex = 0
        var bestValue = values[offset]
        for idx in 1..<count {
            let candidate = values[offset + idx]
            if candidate > bestValue {
                bestValue = candidate
                bestIndex = idx
            }
        }
        return (bestIndex, bestValue)
    }
}
