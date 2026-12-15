import Foundation

/// Optional presentation files travel with the package. The manifest remains
/// the authority for geometry, page locations, attribution and identity.
public struct EarthAssetPreview: Codable, Equatable, Sendable
{
    public static let metadataName = "metadata.json"
    public static let thumbnailName = "thumbnail.png"
    public static let maximumMetadataBytes = 16 * 1024
    public static let maximumThumbnailBytes = 1024 * 1024
    public static let width = 512
    public static let height = 320

    public let version: Int
    public let name: String
    public let manifestSHA256: String
    public let thumbnailSHA256: String
    public let profile: String
    public let origin: SIMD3<Double>
    public let bounds: EarthAssetBounds
    public let regionCount: Int
    public let pageBytes: Int

    public init(name: String, catalog: EarthAssetCatalog, thumbnail: Data) throws
    {
        guard !name.isEmpty, name.utf8.count <= 1024,
              !thumbnail.isEmpty, thumbnail.count <= Self.maximumThumbnailBytes
        else { throw EarthAssetError.invalidIndex }
        version = 1
        self.name = name
        manifestSHA256 = catalog.sha256
        thumbnailSHA256 = EarthAssetCatalog.digest(thumbnail)
        profile = catalog.manifest.profile
        origin = catalog.manifest.origin
        bounds = catalog.bounds
        regionCount = catalog.manifest.regions.count
        pageBytes = catalog.manifest.regions.reduce(0)
        { total, region in
            total + region.overview.byteCount + region.detail.byteCount
                + (region.intermediate?.distant.byteCount ?? 0) + (region.intermediate?.medium.byteCount ?? 0)
        }
    }

    public init(metadata: Data, thumbnail: Data, catalog: EarthAssetCatalog) throws
    {
        guard metadata.count <= Self.maximumMetadataBytes else { throw EarthAssetError.capacityExceeded }
        let record = try JSONDecoder().decode(Self.self, from: metadata)
        guard record.version == 1 else { throw EarthAssetError.unsupportedFormat }
        try self.init(name: record.name, catalog: catalog, thumbnail: thumbnail)
        guard self == record else { throw EarthAssetError.integrityMismatch }
    }
}
