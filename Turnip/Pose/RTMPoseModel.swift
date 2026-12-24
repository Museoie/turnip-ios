import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import TensorFlowLite

/// Top-down 2D pose engine backed by two TFLite fp16 models: `RTMDet-nano` (person detector,
/// `320×320` BGR) and `RTMPose-t` (`256×192` RGB SimCC), plus Phase 0 isotonic score calibration.
///
/// Default pose engine loaded via `PoseEngineLoader.load()`.
actor RTMPoseModel: PoseEngine {
    static let engineIdentifier = "rtmpose-t-256x192"
    static let detectorResource = "rtmdet_nano_person_fp16"
    static let poseResource = "rtmpose_t_256x192_fp16"
    static let calibrationResource = "calibration_rtmpose_t"

    nonisolated var engineIdentifier: String { Self.engineIdentifier }
    nonisolated let inputPreparer = PoseInputPreparer(longSide: RTMDetDecoder.inputSize)

    private let detectorInterpreter: Interpreter
    private let poseInterpreter: Interpreter
    private let detectorBoxesOutputIndex: Int
    private let detectorScoresOutputIndex: Int
    private let poseSimCCXOutputIndex: Int
    private let poseSimCCYOutputIndex: Int
    private let calibration: PoseScoreCalibration?
    private let ciContext = CIContext()

    nonisolated static func load() async throws -> RTMPoseModel {
        try RTMPoseModel()
    }

    /// Throws unless `shape` equals `expected`. Pure so it can be unit-tested without the `.tflite`
    /// binaries.
    static func validateShape(
        _ shape: [Int],
        expected: [Int],
        modelName: String,
        tensorName: String
    ) throws {
        guard shape == expected else {
            throw PoseError.inferenceFailed(
                "Bundled \(modelName) \(tensorName) is \(shape), expected \(expected). "
                    + "See Turnip/Models/README.md for the pose-models-v1 release artifacts.")
        }
    }

    private init() throws {
        guard let detPath = Bundle.main.path(
            forResource: Self.detectorResource, ofType: "tflite", inDirectory: "Models"
        ), let posePath = Bundle.main.path(
            forResource: Self.poseResource, ofType: "tflite", inDirectory: "Models"
        ) else {
            throw PoseError.modelNotFound
        }

        do {
            detectorInterpreter = try Interpreter(modelPath: detPath)
            try detectorInterpreter.allocateTensors()
            poseInterpreter = try Interpreter(modelPath: posePath)
            try poseInterpreter.allocateTensors()
        } catch {
            throw PoseError.inferenceFailed(
                "Failed to load RTMPose models: \(error.localizedDescription)")
        }

        let detInput = try detectorInterpreter.input(at: 0)
        try Self.validateShape(
            detInput.shape.dimensions, expected: RTMDetDecoder.expectedInputShape,
            modelName: Self.detectorResource, tensorName: "input")
        guard detInput.dataType == .float32 else {
            throw PoseError.inferenceFailed("RTMDet input wants \(detInput.dataType), expected float32")
        }
        (detectorBoxesOutputIndex, detectorScoresOutputIndex) = try Self.resolveOutputIndices(
            interpreter: detectorInterpreter,
            firstShape: RTMDetDecoder.expectedBoxesShape,
            secondShape: RTMDetDecoder.expectedScoresShape,
            modelName: Self.detectorResource)

        let poseInput = try poseInterpreter.input(at: 0)
        try Self.validateShape(
            poseInput.shape.dimensions, expected: SimCCDecoder.expectedInputShape,
            modelName: Self.poseResource, tensorName: "input")
        guard poseInput.dataType == .float32 else {
            throw PoseError.inferenceFailed("RTMPose input wants \(poseInput.dataType), expected float32")
        }
        (poseSimCCXOutputIndex, poseSimCCYOutputIndex) = try Self.resolveOutputIndices(
            interpreter: poseInterpreter,
            firstShape: SimCCDecoder.expectedSimCCXShape,
            secondShape: SimCCDecoder.expectedSimCCYShape,
            modelName: Self.poseResource)

        calibration = PoseScoreCalibration.loadBundled(named: Self.calibrationResource)
    }

    func runInference(on pixelBuffer: CVPixelBuffer) throws -> [DetectedPerson] {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        return try runTopDown(on: image)
    }

    func runInference(on input: PoseModelInput) throws -> [DetectedPerson] {
        let width = Int(input.mapping.inputSize.width)
        let height = Int(input.mapping.inputSize.height)
        guard width > 0, height > 0 else { return [] }
        let bgraBuffer = try Self.makeBGRAPixelBuffer(fromRGB: input.tensor, width: width, height: height)
        let image = CIImage(cvPixelBuffer: bgraBuffer)
        let peopleInInputSpace = try runTopDown(on: image)
        return peopleInInputSpace.map(input.mapping.frameNormalized(person:))
    }

    private func runTopDown(on sourceImage: CIImage) throws -> [DetectedPerson] {
        let extent = sourceImage.extent
        guard extent.width > 0, extent.height > 0 else { return [] }

        let detections = try detectPeople(in: sourceImage)
        if detections.isEmpty { return [] }

        let cropBuffer = try Self.makeBGRAPixelBuffer(
            width: SimCCDecoder.inputWidth, height: SimCCDecoder.inputHeight, fill: 0)
        return try detections.map { detection in
            try estimatePose(for: detection, in: sourceImage, cropBuffer: cropBuffer)
        }
    }

    private func detectPeople(in sourceImage: CIImage) throws -> [RTMDetDetection] {
        let extent = sourceImage.extent
        let ratio = RTMDetDecoder.topLeftLetterboxRatio(sourceWidth: extent.width, sourceHeight: extent.height)
        let detSize = CGFloat(RTMDetDecoder.inputSize)
        let detBuffer = try Self.makeBGRAPixelBuffer(
            width: RTMDetDecoder.inputSize, height: RTMDetDecoder.inputSize, fill: RTMDetDecoder.padValue)

        // Core Image origin is bottom-left; place scaled image at the top-left of the 320×320 target
        // and composite over a 114/255 solid background so pixels outside `detImage.extent` stay 114.
        let scaledHeight = extent.height * ratio
        let translateToOrigin = CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y)
        let scale = CGAffineTransform(scaleX: ratio, y: ratio)
        let placeTopLeft = CGAffineTransform(translationX: 0, y: detSize - scaledHeight)
        let padLevel = CGFloat(RTMDetDecoder.padValue) / 255.0
        let detRect = CGRect(x: 0, y: 0, width: detSize, height: detSize)
        let padBackground = CIImage(color: CIColor(red: padLevel, green: padLevel, blue: padLevel))
            .cropped(to: detRect)
        let detImage = sourceImage
            .transformed(by: translateToOrigin.concatenating(scale).concatenating(placeTopLeft))
            .composited(over: padBackground)
            .cropped(to: detRect)
        ciContext.render(detImage, to: detBuffer)

        let detInput = try RTMDetDecoder.packNormalizedBGR(from: detBuffer)
        try detectorInterpreter.copy(detInput, toInputAt: 0)
        try detectorInterpreter.invoke()
        let rawBoxes = TensorDequantizer.floats(
            fromFloat32: try detectorInterpreter.output(at: detectorBoxesOutputIndex).data)
        let rawScores = TensorDequantizer.floats(
            fromFloat32: try detectorInterpreter.output(at: detectorScoresOutputIndex).data)
        return try RTMDetDecoder.decode(boxes: rawBoxes, scores: rawScores, letterboxRatio: ratio)
    }

    private func estimatePose(
        for detection: RTMDetDetection,
        in sourceImage: CIImage,
        cropBuffer: CVPixelBuffer
    ) throws -> DetectedPerson {
        let extent = sourceImage.extent
        let geometry = SimCCDecoder.boxToCenterScale(detection.box)
        Self.fillBuffer(cropBuffer, value: 0)
        let cropRectCI = CGRect(
            x: extent.origin.x + geometry.center.x - geometry.scale.width / 2,
            y: extent.origin.y + extent.height - (geometry.center.y + geometry.scale.height / 2),
            width: geometry.scale.width,
            height: geometry.scale.height)
        let scaleX = CGFloat(SimCCDecoder.inputWidth) / geometry.scale.width
        let scaleY = CGFloat(SimCCDecoder.inputHeight) / geometry.scale.height
        let cropTransform = CGAffineTransform(translationX: -cropRectCI.origin.x, y: -cropRectCI.origin.y)
            .concatenating(CGAffineTransform(scaleX: scaleX, y: scaleY))
        ciContext.render(sourceImage.transformed(by: cropTransform), to: cropBuffer)

        let poseInput = try SimCCDecoder.packNormalizedRGB(from: cropBuffer)
        try poseInterpreter.copy(poseInput, toInputAt: 0)
        try poseInterpreter.invoke()
        let simccX = TensorDequantizer.floats(
            fromFloat32: try poseInterpreter.output(at: poseSimCCXOutputIndex).data)
        let simccY = TensorDequantizer.floats(
            fromFloat32: try poseInterpreter.output(at: poseSimCCYOutputIndex).data)
        let keypoints = try SimCCDecoder.decode(
            simccX: simccX,
            simccY: simccY,
            geometry: geometry,
            frameSize: extent.size,
            calibration: calibration)
        let box = NormalizedRect(
            minX: Float(detection.box.minX / extent.width),
            maxX: Float(detection.box.maxX / extent.width),
            minY: Float(detection.box.minY / extent.height),
            maxY: Float(detection.box.maxY / extent.height))
        return DetectedPerson(score: detection.score, box: box, keypoints: keypoints)
    }

    private static func resolveOutputIndices(
        interpreter: Interpreter,
        firstShape: [Int],
        secondShape: [Int],
        modelName: String
    ) throws -> (Int, Int) {
        let out0 = try interpreter.output(at: 0)
        let out1 = try interpreter.output(at: 1)
        if out0.shape.dimensions == firstShape && out1.shape.dimensions == secondShape {
            return (0, 1)
        }
        if out0.shape.dimensions == secondShape && out1.shape.dimensions == firstShape {
            return (1, 0)
        }
        throw PoseError.inferenceFailed(
            "Bundled \(modelName) outputs are \(out0.shape.dimensions) and \(out1.shape.dimensions), "
                + "expected \(firstShape) and \(secondShape).")
    }

    private static func makeBGRAPixelBuffer(width: Int, height: Int, fill: UInt8) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
            attributes as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let buffer else {
            throw PoseError.inferenceFailed("Failed to allocate \(width)x\(height) pixel buffer")
        }
        fillBuffer(buffer, value: fill)
        return buffer
    }

    private static func fillBuffer(_ buffer: CVPixelBuffer, value: UInt8) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        memset(base, Int32(value), bytesPerRow * height)
    }

    private static func makeBGRAPixelBuffer(fromRGB rgb: Data, width: Int, height: Int) throws -> CVPixelBuffer {
        guard rgb.count == width * height * 3 else {
            throw PoseError.inferenceFailed("RGB tensor length \(rgb.count) != \(width * height * 3)")
        }
        let buffer = try makeBGRAPixelBuffer(width: width, height: height, fill: 0)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            throw PoseError.inferenceFailed("Failed to lock BGRA buffer")
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let dst = base.assumingMemoryBound(to: UInt8.self)
        rgb.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: UInt8.self)
            for row in 0..<height {
                let rowStart = row * bytesPerRow
                for col in 0..<width {
                    let srcIdx = (row * width + col) * 3
                    let dstIdx = rowStart + col * 4
                    dst[dstIdx] = src[srcIdx + 2]
                    dst[dstIdx + 1] = src[srcIdx + 1]
                    dst[dstIdx + 2] = src[srcIdx]
                    dst[dstIdx + 3] = 255
                }
            }
        }
        return buffer
    }
}
