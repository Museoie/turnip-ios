import Foundation

/// Piecewise-linear isotonic calibration mapping raw SimCC peak scores onto MoveNet's `[0, 1]`
/// confidence scale per COCO joint (fitted in Phase 0 by `turnip-ml/PoseModels/spike/calibrate_scores.py`).
struct PoseScoreCalibration: Equatable, Sendable {
    struct Curve: Decodable, Equatable, Sendable {
        let x: [Float]
        let y: [Float]
    }

    let engine: String
    let joints: [String: Curve]

    init(engine: String, joints: [String: Curve]) {
        self.engine = engine
        self.joints = joints
    }

    init(json: Data) throws {
        let payload = try JSONDecoder().decode(PoseScoreCalibrationPayload.self, from: json)
        guard payload.schemaVersion == 1 else {
            throw PoseError.inferenceFailed(
                "Unsupported calibration schema_version \(payload.schemaVersion)")
        }
        for (joint, curve) in payload.joints {
            guard !curve.x.isEmpty, curve.x.count == curve.y.count else {
                throw PoseError.inferenceFailed("Invalid calibration curve for joint \(joint)")
            }
        }
        engine = payload.engine
        joints = payload.joints
    }

    /// Maps `score` through the joint's piecewise-linear curve, clamping outside the knot range.
    /// Joints missing from the table pass through unchanged.
    func calibrate(score: Float, forJoint name: String) -> Float {
        guard let curve = joints[name], !curve.x.isEmpty else { return score }
        if score <= curve.x[0] { return curve.y[0] }
        let last = curve.x.count - 1
        if score >= curve.x[last] { return curve.y[last] }

        // Binary search for the segment containing `score`.
        var low = 0
        var high = last
        while low + 1 < high {
            let mid = low + (high - low) / 2
            if curve.x[mid] <= score {
                low = mid
            } else {
                high = mid
            }
        }
        let span = curve.x[high] - curve.x[low]
        guard span > 0 else { return curve.y[low] }
        let fraction = (score - curve.x[low]) / span
        return curve.y[low] + fraction * (curve.y[high] - curve.y[low])
    }

    /// Loads a bundled calibration JSON from `Turnip/Models/` when present.
    static func loadBundled(named resource: String = "calibration_rtmpose_t") -> PoseScoreCalibration? {
        guard let url = Bundle.main.url(forResource: resource, withExtension: "json", subdirectory: "Models"),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return try? PoseScoreCalibration(json: data)
    }
}

private struct PoseScoreCalibrationPayload: Decodable {
    let schemaVersion: Int
    let engine: String
    let joints: [String: PoseScoreCalibration.Curve]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case engine
        case joints
    }
}
