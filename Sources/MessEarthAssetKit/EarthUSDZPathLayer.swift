import Foundation

/// Digest and size cover the entire inert USDA member, including its wrapper.
public struct EarthUSDZPathDescriptor: Codable, Equatable, Sendable
{
    public let name: String
    public let byteCount: Int
    public let sha256: String

    init(layer: Data)
    {
        name = EarthUSDZPathLayer.name
        byteCount = layer.count
        sha256 = EarthAssetCatalog.digest(layer)
    }

    private enum CodingKeys: CodingKey { case name, byteCount, sha256 }

    public init(from decoder: any Decoder) throws
    {
        try EarthPathFields.check(decoder, ["name", "byteCount", "sha256"])
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        name = try fields.decode(String.self, forKey: .name)
        byteCount = try fields.decode(Int.self, forKey: .byteCount)
        sha256 = try fields.decode(String.self, forKey: .sha256)
        guard name == EarthUSDZPathLayer.name, (1 ... EarthUSDZPathLayer.maximumBytes).contains(byteCount),
              sha256.utf8.count == 64, sha256.utf8.allSatisfy({ (48 ... 57).contains($0) || (97 ... 102).contains($0) })
        else { throw EarthExportPathCollection.Issue.invalid }
    }
}

// An omitted descriptor is valid. A present null must fail decoding.
extension KeyedDecodingContainer
{
    public func decodeIfPresent(_ type: EarthUSDZPathDescriptor.Type, forKey key: Key) throws -> EarthUSDZPathDescriptor?
    { contains(key) ? try decode(type, forKey: key) : nil }
}

public struct EarthUSDZPathLayer: Sendable
{
    public static let name = "paths.usda"
    private static let prefix = Data("#usda 1.0\n(\n customLayerData = {\n  string messEarthPaths = \"".utf8)
    private static let suffix = Data("\"\n }\n)\n".utf8)
    public static let maximumBytes = prefix.count + (EarthExportPathCollection.maximumBytes + 2) / 3 * 4 + suffix.count

    public let bytes: Data
    public let descriptor: EarthUSDZPathDescriptor

    public init(_ paths: EarthExportPathCollection, widthMeters: Double, depthMeters: Double, rotationDegrees: Double) throws
    {
        let json = try paths.encoded()
        try Self.checkFootprint(paths, width: widthMeters, depth: depthMeters, rotation: rotationDegrees)
        bytes = Self.prefix + json.base64EncodedData() + Self.suffix
        descriptor = EarthUSDZPathDescriptor(layer: bytes)
    }

    private static func checkFootprint(_ collection: EarthExportPathCollection, width: Double, depth: Double, rotation: Double) throws
    {
        guard width > 0, width <= 2 * .pi * 6378137, depth > 0, depth <= .pi * 6378137,
              (0 ..< 360).contains(rotation) else { throw EarthExportPathCollection.Issue.invalid }
        let angle = rotation * .pi / 180
        let c = cos(angle), s = sin(angle)
        for path in collection.paths
        {
            try Task.checkCancellation()
            for point in path.positions
            {
                guard abs(c * point.x + s * point.z) <= width / 2, abs(c * point.z - s * point.x) <= depth / 2
                else { throw EarthExportPathCollection.Issue.outsideCapture }
            }
        }
    }

    /// Admission for the optional, inert layer of an original mesh export.
    /// Callers remain responsible for the archive directory and mesh validation.
    public static func read(metadata: Data, layer: Data?) throws -> EarthExportPathCollection?
    {
        guard metadata.count <= 1024 * 1024 else { throw EarthExportPathCollection.Issue.tooLarge }
        let decoder = JSONDecoder()
        guard let descriptor = try decoder.decode(Declaration.self, from: metadata).paths else
        {
            guard layer == nil else { throw EarthExportPathCollection.Issue.invalid }
            return nil
        }
        let profile = try decoder.decode(Profile.self, from: metadata)
        let request = profile.captureIdentity.request
        guard profile.formatVersion == 1, profile.preparationComplete, profile.coversEntireSource,
              profile.sourceTriangleCount > 0, profile.sourceTriangleCount == profile.triangleCount,
              profile.maximumErrorMeters == 0, profile.captureIdentity.formatVersion == 1,
              request.center == profile.geographicOrigin, let bytes = layer, bytes.count == descriptor.byteCount,
              EarthAssetCatalog.digest(bytes) == descriptor.sha256,
              bytes.count > prefix.count + suffix.count, bytes.starts(with: prefix), bytes.suffix(suffix.count) == suffix
        else { throw EarthExportPathCollection.Issue.invalid }
        let encoded = bytes.dropFirst(prefix.count).dropLast(suffix.count)
        guard let json = Data(base64Encoded: encoded), json.base64EncodedData() == encoded
        else { throw EarthExportPathCollection.Issue.invalid }
        let paths = try EarthExportPathCollection.read(json, assetReference: profile.sourceIdentifier, origin: profile.geographicOrigin)
        try checkFootprint(paths, width: request.widthMeters, depth: request.depthMeters, rotation: request.rotationDegrees)
        return paths
    }

    private struct Declaration: Decodable
    {
        let paths: EarthUSDZPathDescriptor?

        enum Keys: CodingKey { case paths, optimization, glbDestinationProfile, buildingSettings, unsharedVertexCount, pointCount, voxelCount }

        init(from decoder: any Decoder) throws
        {
            let fields = try decoder.container(keyedBy: Keys.self)
            guard fields.contains(.paths) else { paths = nil; return }
            guard fields.allKeys.count == 1 else { throw EarthExportPathCollection.Issue.unsupported }
            paths = try fields.decode(EarthUSDZPathDescriptor.self, forKey: .paths)
        }
    }

    private struct Profile: Decodable
    {
        struct Identity: Decodable
        {
            struct Request: Decodable
            {
                let center: EarthExportPathCollection.Origin
                let widthMeters, depthMeters, rotationDegrees: Double

                enum Keys: CodingKey { case center, widthMeters, depthMeters, rotationDegrees }

                init(from decoder: any Decoder) throws
                {
                    let fields = try decoder.container(keyedBy: Keys.self)
                    center = try fields.decode(EarthExportPathCollection.Origin.self, forKey: .center)
                    widthMeters = try fields.decode(Double.self, forKey: .widthMeters)
                    depthMeters = try fields.decode(Double.self, forKey: .depthMeters)
                    // EarthDownloadRequest omits rotation exactly for north-up captures.
                    rotationDegrees = try fields.contains(.rotationDegrees) ? fields.decode(Double.self, forKey: .rotationDegrees) : 0
                }
            }

            let formatVersion: Int
            let request: Request
        }

        let formatVersion: Int
        let sourceIdentifier: String
        let geographicOrigin: EarthExportPathCollection.Origin
        let captureIdentity: Identity
        let preparationComplete, coversEntireSource: Bool
        let sourceTriangleCount, triangleCount: Int
        let maximumErrorMeters: Double
    }
}
