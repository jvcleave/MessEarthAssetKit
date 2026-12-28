import CryptoKit
import Foundation

public enum EarthAssetError: Error, Equatable, Sendable
{
    case unsupportedFormat
    case invalidIndex
    case invalidPage
    case integrityMismatch
    case capacityExceeded
}

public struct EarthAssetBounds: Codable, Sendable, Equatable
{
    public let minimum: SIMD3<Float>
    public let maximum: SIMD3<Float>

    public init(minimum: SIMD3<Float>, maximum: SIMD3<Float>)
    {
        self.minimum = minimum
        self.maximum = maximum
    }

    var isValid: Bool
    {
        (0 ..< 3).allSatisfy { minimum[$0].isFinite && maximum[$0].isFinite && minimum[$0] <= maximum[$0] }
    }
}

/// Regions belong to root zero. File names and archive ranges are derived
/// from validated region identifiers and page lengths.
public struct EarthAssetCatalog: Sendable
{
    public static let maximumManifestBytes = 4 * 1024 * 1024
    /// Default bounded read for hosts supporting expanded cities. Older
    /// versions still enforce maximumManifestBytes after version dispatch.
    public static let maximumExpandedManifestBytes = 64 * 1024 * 1024
    public static let maximumRegions = 4096
    public static let maximumOverviewBytes = 64 * 1024 * 1024
    public static let maximumPageBytes = 128 * 1024 * 1024
    public static let manifestName = "manifest.json"

    public enum Level: UInt32, Sendable { case overview = 0, detail = 1 }

    public struct File: Codable, Sendable
    {
        public let name: String
        public let byteCount: Int
        public let sha256: String

        init(name: String, bytes: Data)
        {
            self.name = name
            byteCount = bytes.count
            sha256 = EarthAssetCatalog.digest(bytes)
        }

        func validate(name: String) throws
        {
            guard self.name == name, (1 ... EarthAssetCatalog.maximumPageBytes).contains(byteCount),
                  EarthAssetCatalog.isDigest(sha256) else { throw EarthAssetError.invalidIndex }
        }
    }

    public static let maximumPackBytes = 64 * 1024 * 1024
    public static let maximumCityBaseBytes = 320 * 1024 * 1024
    public static let maximumCityPageBytes = 8 * 1024 * 1024

    /// All refinements use the full-bounds EAR1 detail layout. The native
    /// page is byte-identical to the corresponding spatial export.
    public enum Refinement: Int, CaseIterable, Sendable
    {
        case distant, medium, native

        public var textureLimit: Int
        {
            switch self
            {
                case .distant: 128
                case .medium: 256
                case .native: 16384
            }
        }
    }

    public struct Intermediate: Codable, Sendable
    {
        public let distant: File
        public let medium: File

        public init(id: Int, distant: Data, medium: Data)
        {
            self.distant = File(name: "distant-\(id).bin", bytes: distant)
            self.medium = File(name: "medium-\(id).bin", bytes: medium)
        }
    }

    public struct Slice: Sendable
    {
        public let regionID: Int
        public let level: Refinement
        public let pack: Int
        public let range: Range<Int>
        public let file: File
    }

    public struct Pack: Sendable
    {
        public let name: String
        public fileprivate(set) var pages: [Slice] = []
        public var byteCount: Int { pages.last?.range.upperBound ?? 0 }
    }

    public let packs: [Pack]
    private let refinements: [Int: [Slice]]

    public func slice(_ id: Int, level: Refinement) throws -> Slice
    {
        guard let pages = refinements[id] else { throw EarthAssetError.invalidIndex }
        return pages[level.rawValue]
    }

    public struct Region: Codable, Sendable, Identifiable
    {
        public let id: Int
        public let parentID: Int
        public let bounds: EarthAssetBounds
        public let sourceSHA256: String
        public let overviewErrorMeters: Float
        public let overview: File
        public let detail: File
        public let intermediate: Intermediate?

        public init(id: Int, bounds: EarthAssetBounds, sourceSHA256: String, overviewErrorMeters: Float, overview: Data, detail: Data, intermediate: Intermediate? = nil)
        {
            self.id = id
            self.intermediate = intermediate
            parentID = 0
            self.bounds = bounds
            self.sourceSHA256 = sourceSHA256
            self.overviewErrorMeters = overviewErrorMeters
            self.overview = File(name: "overview-\(id).bin", bytes: overview)
            self.detail = File(name: "detail-\(id).bin", bytes: detail)
        }

        public func file(_ level: Level) -> File
        { level == .overview ? overview : detail }
    }

    /// Optional provenance for a complete distant representation. Both levels
    /// use the reduced geometry. The detail image is also an optimized copy.
    public struct OptimizedOverview: Codable, Equatable, Sendable
    {
        public let detailTextureDimension: Int
        public let sourceTriangleCount: Int

        public init(detailTextureDimension: Int, sourceTriangleCount: Int)
        {
            self.detailTextureDimension = detailTextureDimension
            self.sourceTriangleCount = sourceTriangleCount
        }
    }

    /// One complete column with two independently captured surfaces.
    /// Request spacing controls selection. It does not bound the difference
    /// between two acquisitions of the same location.
    public struct Neighborhood: Codable, Sendable
    {
        public let regionID: Int
        public let detailSourceSHA256: String
        public let overviewBounds: EarthAssetBounds
        public let detailBounds: EarthAssetBounds
        public let overviewRequestMeters: Float
        public let detailRequestMeters: Float

        public init(
            regionID: Int,
            detailSourceSHA256: String,
            overviewBounds: EarthAssetBounds,
            detailBounds: EarthAssetBounds,
            overviewRequestMeters: Float,
            detailRequestMeters: Float
        )
        {
            self.regionID = regionID
            self.detailSourceSHA256 = detailSourceSHA256
            self.overviewBounds = overviewBounds
            self.detailBounds = detailBounds
            self.overviewRequestMeters = overviewRequestMeters
            self.detailRequestMeters = detailRequestMeters
        }
    }

    public struct Manifest: Codable, Sendable
    {
        public let version: Int
        public let profile: String
        public let sourceSHA256: String
        public let coversEntireSource: Bool
        /// WGS84 latitude and longitude in degrees, ellipsoid height in meters.
        public let origin: SIMD3<Double>
        public let attributions: [String]
        public let overviewTriangleFraction: Float
        public let maximumErrorMeters: Float
        public let overviewTextureDimension: Int
        public let regions: [Region]
        public let optimizedOverview: OptimizedOverview?
        public let neighborhood: Neighborhood?
        public fileprivate(set) var paths: File?
    }

    public let manifest: Manifest
    /// Identity of the exact manifest bytes, including the hashes of every page.
    public let sha256: String
    public let bounds: EarthAssetBounds
    public let overviewByteCount: Int
    private let indices: [Int: Int]

    public static func encode(
        sourceSHA256: String,
        coversEntireSource: Bool,
        origin: SIMD3<Double>,
        attributions: [String],
        overviewTriangleFraction: Float,
        maximumErrorMeters: Float,
        overviewTextureDimension: Int,
        regions: [Region],
        optimizedOverview: OptimizedOverview? = nil,
        neighborhood: Neighborhood? = nil,
        expandedCity: Bool = false
    ) throws -> Data
    {
        let city = regions.first?.intermediate != nil
        guard !expandedCity || city else { throw EarthAssetError.invalidIndex }
        let manifest = Manifest(
            version: city ? (expandedCity ? 4 : 3) : (neighborhood == nil ? 1 : 2),
            profile: city ? "opaque-unlit-city-rgba8" : (neighborhood == nil ? "opaque-unlit-rgba8" : "opaque-unlit-neighborhood-rgba8"),
            sourceSHA256: sourceSHA256,
            coversEntireSource: coversEntireSource,
            origin: origin,
            attributions: attributions,
            overviewTriangleFraction: overviewTriangleFraction,
            maximumErrorMeters: maximumErrorMeters,
            overviewTextureDimension: overviewTextureDimension,
            regions: regions,
            optimizedOverview: optimizedOverview,
            neighborhood: neighborhood
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(manifest)
        _ = try Self(manifestData: bytes)
        return bytes
    }

    public init(manifestData: Data, expectedSHA256: String? = nil) throws
    {
        guard manifestData.count <= Self.maximumExpandedManifestBytes else { throw EarthAssetError.capacityExceeded }
        if manifestData.count > Self.maximumManifestBytes
        {
            struct Header: Decodable { let version: Int }
            guard let header = try? JSONDecoder().decode(Header.self, from: manifestData), header.version == 4
            else { throw EarthAssetError.capacityExceeded }
        }
        sha256 = Self.digest(manifestData)
        if let expectedSHA256, sha256 != expectedSHA256 { throw EarthAssetError.integrityMismatch }
        do { manifest = try JSONDecoder().decode(Manifest.self, from: manifestData) }
        catch { throw EarthAssetError.invalidIndex }
        let expanded = manifest.version == 4
        switch (manifest.version, manifest.profile, manifest.neighborhood)
        {
            case (1, "opaque-unlit-rgba8", nil): break
            case (3, "opaque-unlit-city-rgba8", nil), (4, "opaque-unlit-city-rgba8", nil):
                guard expanded || manifest.coversEntireSource, manifest.optimizedOverview == nil,
                      manifest.overviewTextureDimension == 64 else { throw EarthAssetError.invalidIndex }
            case let (2, "opaque-unlit-neighborhood-rgba8", pair?):
                guard manifest.optimizedOverview != nil, Self.isDigest(pair.detailSourceSHA256),
                      pair.detailSourceSHA256 != manifest.sourceSHA256,
                      pair.overviewRequestMeters.isFinite, pair.overviewRequestMeters > pair.detailRequestMeters,
                      pair.detailRequestMeters > 0, pair.overviewBounds.isValid, pair.detailBounds.isValid,
                      let region = manifest.regions.first(where: { $0.id == pair.regionID }),
                      region.sourceSHA256 == pair.detailSourceSHA256
                else { throw EarthAssetError.invalidIndex }
                for axis in 0 ..< 3
                {
                    guard region.bounds.minimum[axis] == min(pair.overviewBounds.minimum[axis], pair.detailBounds.minimum[axis]),
                          region.bounds.maximum[axis] == max(pair.overviewBounds.maximum[axis], pair.detailBounds.maximum[axis]),
                          max(pair.overviewBounds.minimum[axis], pair.detailBounds.minimum[axis])
                          <= min(pair.overviewBounds.maximum[axis], pair.detailBounds.maximum[axis])
                    else { throw EarthAssetError.invalidIndex }
                }
            default: throw EarthAssetError.unsupportedFormat
        }
        guard Self.isDigest(manifest.sourceSHA256), (-90 ... 90).contains(manifest.origin.x),
              (-180 ... 180).contains(manifest.origin.y), manifest.origin.z.isFinite,
              manifest.overviewTriangleFraction > 0, manifest.overviewTriangleFraction <= 1,
              manifest.maximumErrorMeters.isFinite, manifest.maximumErrorMeters >= 0,
              (1 ... 1024).contains(manifest.overviewTextureDimension),
              expanded || manifest.regions.count <= Self.maximumRegions,
              let first = manifest.regions.first else { throw EarthAssetError.invalidIndex }

        if let optimized = manifest.optimizedOverview
        {
            guard manifest.coversEntireSource, optimized.sourceTriangleCount > 0,
                  (manifest.overviewTextureDimension ... 1024).contains(optimized.detailTextureDimension)
            else { throw EarthAssetError.invalidIndex }
        }

        var lookup: [Int: Int] = [:]
        var archives: [Pack] = []
        var slices: [Int: [Slice]] = [:]
        let city = manifest.version == 3 || expanded
        if let paths = manifest.paths
        {
            guard city, manifest.coversEntireSource else { throw EarthAssetError.unsupportedFormat }
            try paths.validate(name: Self.pathName)
            guard paths.byteCount <= Self.maximumPathBytes else { throw EarthAssetError.capacityExceeded }
        }
        let pageLimit = expanded ? Self.maximumPackBytes : Self.maximumCityPageBytes
        var bytes = 0
        var minimum = first.bounds.minimum
        var maximum = first.bounds.maximum
        for (offset, region) in manifest.regions.enumerated()
        {
            if offset.isMultiple(of: 1024) { try Task.checkCancellation() }
            guard region.id > 0, UInt32(exactly: region.id) != nil, region.parentID == 0,
                  lookup.updateValue(offset, forKey: region.id) == nil, region.bounds.isValid,
                  Self.isDigest(region.sourceSHA256), region.overviewErrorMeters.isFinite,
                  region.overviewErrorMeters >= 0, region.overviewErrorMeters <= manifest.maximumErrorMeters,
                  region.overview.sha256 != region.detail.sha256 else { throw EarthAssetError.invalidIndex }
            try region.overview.validate(name: "overview-\(region.id).bin")
            try region.detail.validate(name: "detail-\(region.id).bin")
            bytes += region.overview.byteCount
            guard expanded || bytes <= (city ? Self.maximumCityBaseBytes : Self.maximumOverviewBytes)
            else { throw EarthAssetError.capacityExceeded }
            guard (region.intermediate != nil) == city else { throw EarthAssetError.invalidIndex }
            if let middle = region.intermediate
            {
                try middle.distant.validate(name: "distant-\(region.id).bin")
                try middle.medium.validate(name: "medium-\(region.id).bin")
                guard region.overview.byteCount <= pageLimit else { throw EarthAssetError.capacityExceeded }
                for (level, file) in zip(Refinement.allCases, [middle.distant, middle.medium, region.detail])
                {
                    guard file.byteCount <= pageLimit else { throw EarthAssetError.capacityExceeded }
                    if archives.isEmpty || (archives.last?.byteCount ?? 0) + file.byteCount > Self.maximumPackBytes
                    {
                        guard expanded || archives.count < 96 else { throw EarthAssetError.capacityExceeded }
                        archives.append(Pack(name: "levels-\(archives.count).bin"))
                    }
                    let index = archives.count - 1
                    let start = archives[index].byteCount
                    let slice = Slice(regionID: region.id, level: level, pack: index, range: start ..< start + file.byteCount, file: file)
                    archives[index].pages.append(slice)
                    slices[region.id, default: []].append(slice)
                }
            }
            for axis in 0 ..< 3
            {
                minimum[axis] = min(minimum[axis], region.bounds.minimum[axis])
                maximum[axis] = max(maximum[axis], region.bounds.maximum[axis])
            }
        }
        packs = archives
        refinements = slices
        indices = lookup
        bounds = EarthAssetBounds(minimum: minimum, maximum: maximum)
        overviewByteCount = bytes
    }

    public static let pathName = "paths.json"
    public static let maximumPathBytes = 8 * 1024 * 1024

    /// Attach a caller-validated collection to a complete standard city.
    /// Regenerate preview metadata against the returned manifest before publication.
    public func manifestAddingPaths(_ bytes: Data) throws -> Data
    {
        try Task.checkCancellation()
        guard manifest.paths == nil else { throw EarthAssetError.invalidIndex }
        guard bytes.count <= Self.maximumPathBytes else { throw EarthAssetError.capacityExceeded }
        var updated = manifest
        updated.paths = File(name: Self.pathName, bytes: bytes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let result = try encoder.encode(updated)
        _ = try Self(manifestData: result).readPaths { _, _ in bytes }
        return result
    }

    /// Checks the package binding and V1 frame. The consumer decodes and
    /// validates the route geometry before using or forwarding the resource.
    public func readPaths(_ load: (String, Int) throws -> Data) throws -> Data?
    {
        guard let file = manifest.paths else { return nil }
        try Task.checkCancellation()
        let bytes = try load(file.name, file.byteCount)
        guard bytes.count == file.byteCount, Self.digest(bytes) == file.sha256 else { throw EarthAssetError.integrityMismatch }
        struct Header: Decodable
        {
            struct Origin: Decodable { let latitude, longitude, ellipsoidHeight: Double }
            let formatVersion: Int
            let assetReference: String
            let geographicOrigin: Origin
        }
        guard !bytes.contains(0), String(validating: bytes, as: UTF8.self) != nil,
              let header = try? JSONDecoder().decode(Header.self, from: bytes),
              header.formatVersion == 1, header.assetReference == manifest.sourceSHA256,
              header.geographicOrigin.latitude == manifest.origin.x,
              header.geographicOrigin.longitude == manifest.origin.y,
              header.geographicOrigin.ellipsoidHeight == manifest.origin.z
        else { throw EarthAssetError.invalidIndex }
        return bytes
    }

    public func region(_ id: Int) throws -> Region
    {
        guard let index = indices[id] else { throw EarthAssetError.invalidIndex }
        return manifest.regions[index]
    }

    public func decode(_ bytes: Data, regionID: Int, refinement: Refinement) throws -> EarthAssetPage
    {
        try Task.checkCancellation()
        let file = try slice(regionID, level: refinement).file
        guard bytes.count == file.byteCount, Self.digest(bytes) == file.sha256 else { throw EarthAssetError.integrityMismatch }
        return try EarthAssetPage(bytes: bytes, region: region(regionID), level: .detail, maximumDimension: refinement.textureLimit)
    }

    /// For city detail, read the native slice of the corresponding pack.
    public func decode(_ bytes: Data, regionID: Int, level: Level) throws -> EarthAssetPage
    {
        try Task.checkCancellation()
        let region = try region(regionID)
        let file = region.file(level)
        guard bytes.count == file.byteCount, Self.digest(bytes) == file.sha256 else { throw EarthAssetError.integrityMismatch }
        let limit = manifest.optimizedOverview?.detailTextureDimension ?? 16384
        if let pair = manifest.neighborhood, pair.regionID == regionID
        {
            return try EarthAssetPage(
                bytes: bytes,
                region: region,
                level: level,
                maximumDimension: level == .overview ? limit : 16384,
                exactBounds: level == .overview ? pair.overviewBounds : pair.detailBounds
            )
        }
        return try EarthAssetPage(
            bytes: bytes,
            region: region,
            level: level,
            maximumDimension: level == .overview ? manifest.overviewTextureDimension : limit,
            exactBounds: region.intermediate == nil ? nil : region.bounds
        )
    }

    static func digest(_ bytes: Data) -> String
    { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }

    private static func isDigest(_ value: String) -> Bool
    { value.utf8.count == 64 && value.utf8.allSatisfy { (48 ... 57).contains($0) || (97 ... 102).contains($0) } }
}

// Only the path file is optional. Require a complete, closed descriptor
// whenever the key is present, including when it is explicitly null.
private extension KeyedDecodingContainer
{
    func decodeIfPresent(_ type: EarthAssetCatalog.File.Type, forKey key: Key) throws -> EarthAssetCatalog.File?
    {
        guard contains(key) else { return nil }
        let fields = try nestedContainer(keyedBy: AssetFileField.self, forKey: key)
        guard Set(fields.allKeys.map(\.stringValue)) == ["name", "byteCount", "sha256"] else { throw EarthAssetError.invalidIndex }
        return try decode(type, forKey: key)
    }
}

private struct AssetFileField: CodingKey
{
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}
