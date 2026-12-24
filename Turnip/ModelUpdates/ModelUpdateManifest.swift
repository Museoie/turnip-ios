import Foundation

/// The trick-model manifest turnip-farm serves at `<baseURL>/api/models/current`
/// (`MODEL_CONTRACT.md` §1).
///
/// Decodes only the fields the update acts on. The rest (`output_desc`, `vocabulary`,
/// `name_metrics` and the others) stays in `json`, the document exactly as served, which the store
/// keeps beside the artifact for whatever reads it later. The farm's descriptor and metric fields
/// are free-form JSONB, so a change in their shape can't stop a model from arriving.
///
/// `r2_key` is never decoded: it names the artifact's place in the farm's bucket, slashes and
/// all, and the store names its files after `version` instead.
struct ModelUpdateManifest: Sendable {
    let version: ModelVersion
    /// The presigned R2 GET the artifact downloads from. It expires 15 minutes after the farm
    /// served it, so the copy kept in `json` is provenance, never something to fetch.
    let url: URL
    /// Lowercase hex SHA-256 of the artifact's bytes, checked before anything is staged.
    let sha256: String
    /// The artifact's length in bytes, checked with `sha256`; `nil` when the farm has none.
    let byteSize: Int?
    /// The oldest app version the model works with, as dotted numbers (`"0.2.0"`); `nil` when
    /// it works with all of them.
    let minClientVersion: String?
    /// Pose engines the model was validated on (`input_desc.pose_engine`); `nil` on older
    /// manifests that predate the field.
    let poseEngines: [String]?
    /// The manifest exactly as the farm served it.
    let json: Data

    /// Decodes the farm's manifest. Anything that doesn't decode is `invalidManifest`.
    init(json: Data) throws {
        let fields: ManifestFields
        do {
            fields = try JSONDecoder().decode(ManifestFields.self, from: json)
        } catch {
            throw ModelUpdateError.invalidManifest
        }
        version = fields.version
        url = fields.url
        sha256 = fields.sha256
        byteSize = fields.byteSize
        minClientVersion = fields.minClientVersion
        poseEngines = fields.inputDesc?.poseEngine
        self.json = json
    }

    /// Whether an app at `clientVersion` (its `CFBundleShortVersionString`) may take this model:
    /// the manifest names no minimum, or the app is at least that minimum, compared as dotted
    /// numbers with missing components counting as 0 (`"1.1"` is `"1.1.0"`). A version on either
    /// side that isn't dotted numbers can't be compared, so the model is skipped.
    func admits(clientVersion: String?) -> Bool {
        guard let minClientVersion else { return true }
        guard let minimum = Self.numericComponents(minClientVersion),
              let client = clientVersion.flatMap(Self.numericComponents)
        else { return false }
        let width = max(minimum.count, client.count)
        let padded = { (parts: [Int]) in parts + Array(repeating: 0, count: width - parts.count) }
        return !padded(client).lexicographicallyPrecedes(padded(minimum))
    }

    /// Whether this model was validated on `poseEngine` (`MODEL_CONTRACT.md` §1). When
    /// `input_desc.pose_engine` is absent (pre-migration manifests), any engine is admitted.
    func admits(poseEngine: String) -> Bool {
        guard let poseEngines, !poseEngines.isEmpty else { return true }
        return poseEngines.contains(poseEngine)
    }

    private static func numericComponents(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part in
            part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil
        }
        return numbers.count == parts.count ? numbers : nil
    }
}

/// Subset of `input_desc` read by the update client.
private struct ManifestInputDesc: Decodable {
    let poseEngine: [String]?

    enum CodingKeys: String, CodingKey {
        case poseEngine = "pose_engine"
    }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self) {
            poseEngine = try container.decodeIfPresent([String].self, forKey: .poseEngine)
            return
        }
        // turnip-farm may serve JSONB fields as JSON strings.
        let single = try decoder.singleValueContainer()
        if let rawString = try? single.decode(String.self),
           let data = rawString.data(using: .utf8),
           let parsed = try? JSONDecoder().decode(ManifestInputDescObject.self, from: data) {
            poseEngine = parsed.poseEngine
            return
        }
        poseEngine = nil
    }
}

private struct ManifestInputDescObject: Decodable {
    let poseEngine: [String]?

    enum CodingKeys: String, CodingKey {
        case poseEngine = "pose_engine"
    }
}

/// The manifest fields the update acts on, under the farm's keys.
private struct ManifestFields: Decodable {
    let version: ModelVersion
    let url: URL
    let sha256: String
    let byteSize: Int?
    let minClientVersion: String?
    let inputDesc: ManifestInputDesc?

    enum CodingKeys: String, CodingKey {
        case version, url, sha256
        case byteSize = "byte_size"
        case minClientVersion = "min_client_version"
        case inputDesc = "input_desc"
    }
}
