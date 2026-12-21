import CryptoKit
import Foundation

public enum EarthCompactError: Error, Sendable, Equatable
{
    case mismatchedPackage
    case unsupportedCodec
    case invalidPackLength
    case invalidStream
    case meshOrderMismatch
    case invalidPreview
}

/// A Compact package keeps a logical v3/v4 city and a physical range index.
/// The caller owns directory access and supplies one bounded range at a time.
public struct EarthCompactCatalog: Sendable
{
    public static let formatIdentifier = "MESSCOMP"
    public static let version = 1
    public static let pathExtension = "messearthcompact"
    public static let manifestName = "compact.bin"
    public static let maximumRegions = 65536
    public static let maximumPackBytes = EarthAssetCatalog.maximumPackBytes
    public static let maximumPageBytes = maximumPackBytes
    public static let maximumDecoderScratchBytes = 64 * 1024
    public static let maximumManifestBytes = EarthCompactIndex.headerBytes + EarthAssetCatalog.maximumExpandedManifestBytes
        + EarthAssetPreview.maximumMetadataBytes + maximumRegions * EarthCompactIndex.regionBytes + EarthCompactIndex.digestBytes

    /// A host with a trusted publication record must pass all three fields.
    public struct Record: Sendable
    {
        public let formatIdentifier: String
        public let version: Int
        public let manifestSHA256: String

        public init(formatIdentifier: String, version: Int, manifestSHA256: String)
        {
            self.formatIdentifier = formatIdentifier
            self.version = version
            self.manifestSHA256 = manifestSHA256
        }
    }

    public enum Level: Int, CaseIterable, Sendable
    {
        case overview, distant, medium, native

        func file(_ region: EarthAssetCatalog.Region) throws -> EarthAssetCatalog.File
        {
            guard let middle = region.intermediate else { throw EarthAssetError.invalidIndex }
            switch self
            {
                case .overview: return region.overview
                case .distant: return middle.distant
                case .medium: return middle.medium
                case .native: return region.detail
            }
        }

        func decode(_ data: Data, city: EarthAssetCatalog, id: Int) throws -> EarthAssetPage
        {
            switch self
            {
                case .overview: try city.decode(data, regionID: id, level: .overview)
                case .distant: try city.decode(data, regionID: id, refinement: .distant)
                case .medium: try city.decode(data, regionID: id, refinement: .medium)
                case .native: try city.decode(data, regionID: id, refinement: .native)
            }
        }
    }

    public enum Codec: Int, Sendable { case verbatim, lzfse }

    public struct Pack: Sendable
    {
        public let name: String
        public internal(set) var byteCount: Int
    }

    public struct Slice: Sendable
    {
        public let regionID: Int
        public let level: Level
        public let pack: Int
        public let range: Range<Int>
        public let codec: Codec
        public let storedSHA256: Data
        public let decodedByteCount: Int
        public let decodedSHA256: String
        fileprivate let meshOrder: Data
    }

    public let sha256: String
    public let cityManifest: Data
    public let city: EarthAssetCatalog
    public let previewMetadata: Data?
    public let preview: EarthAssetPreview?
    public let packs: [Pack]
    private let slices: [Int: [Slice]]

    public init(manifestData: Data, pathExtension: String, record: Record? = nil, thumbnail: Data? = nil) throws
    {
        try Task.checkCancellation()
        guard pathExtension == Self.pathExtension else { throw EarthCompactError.mismatchedPackage }
        if let record, record.formatIdentifier != Self.formatIdentifier || record.version != Self.version
        { throw EarthCompactError.mismatchedPackage }
        guard manifestData.count <= Self.maximumManifestBytes else { throw EarthAssetError.capacityExceeded }
        var cursor = EarthCompactIndex.Cursor(manifestData)
        guard try cursor.take(8) == Data(Self.formatIdentifier.utf8), try cursor.word() == Self.version
        else { throw EarthAssetError.unsupportedFormat }
        let count = try cursor.word()
        let cityLength = try cursor.word()
        let metadataLength = try cursor.word()
        guard count <= Self.maximumRegions, cityLength <= EarthAssetCatalog.maximumExpandedManifestBytes,
              metadataLength <= EarthAssetPreview.maximumMetadataBytes else { throw EarthAssetError.capacityExceeded }
        let bodyLength = EarthCompactIndex.headerBytes + cityLength + metadataLength + count * EarthCompactIndex.regionBytes
        guard count > 0, cityLength > 0, manifestData.count == bodyLength + EarthCompactIndex.digestBytes
        else { throw EarthAssetError.invalidIndex }
        sha256 = EarthAssetCatalog.digest(manifestData)
        if let record, record.manifestSHA256 != sha256 { throw EarthAssetError.integrityMismatch }
        guard Data(SHA256.hash(data: manifestData.prefix(bodyLength))) == manifestData.suffix(EarthCompactIndex.digestBytes)
        else { throw EarthAssetError.integrityMismatch }

        cityManifest = try cursor.take(cityLength)
        city = try EarthCompactIndex.city(cityManifest, expectedCount: count)
        previewMetadata = metadataLength == 0 ? nil : try cursor.take(metadataLength)
        preview = try EarthCompactIndex.preview(metadata: previewMetadata, thumbnail: thumbnail, city: city)
        var layout = EarthCompactIndex.Layout()
        var index: [Int: [Slice]] = [:]
        for region in city.manifest.regions
        {
            try Task.checkCancellation()
            let order = try cursor.take(EarthCompactIndex.digestBytes)
            var pages: [Slice] = []
            for level in Level.allCases
            {
                let file = try level.file(region)
                guard try cursor.word() == region.id, try cursor.word() == level.rawValue else { throw EarthAssetError.invalidIndex }
                let pack = try cursor.word()
                let offset = try cursor.word()
                let length = try cursor.word()
                let decoded = try cursor.word()
                guard let codec = try Codec(rawValue: cursor.word()) else { throw EarthCompactError.unsupportedCodec }
                let digest = try cursor.take(EarthCompactIndex.digestBytes)
                guard decoded <= Self.maximumPageBytes else { throw EarthAssetError.capacityExceeded }
                let placement = try layout.place(length)
                guard decoded == file.byteCount, decoded >= 176, decoded.isMultiple(of: 4),
                      pack == placement.pack, offset == placement.range.lowerBound,
                      codec == .verbatim ? length == decoded : length < decoded
                else { throw EarthAssetError.invalidIndex }
                pages.append(Slice(
                    regionID: region.id,
                    level: level,
                    pack: pack,
                    range: placement.range,
                    codec: codec,
                    storedSHA256: digest,
                    decodedByteCount: decoded,
                    decodedSHA256: file.sha256,
                    meshOrder: order
                ))
            }
            index[region.id] = pages
        }
        packs = layout.packs
        slices = index
    }

    public func slice(_ id: Int, level: Level) throws -> Slice
    {
        guard let pages = slices[id] else { throw EarthAssetError.invalidIndex }
        return pages[level.rawValue]
    }

    /// Supply the actual length of the open pack and only the indicated stored range.
    public func decode(_ bytes: Data, packByteCount: Int, regionID: Int, level: Level) throws -> EarthAssetPage
    {
        try Task.checkCancellation()
        let page = try slice(regionID, level: level)
        guard packs[page.pack].byteCount == packByteCount else { throw EarthCompactError.invalidPackLength }
        guard bytes.count == page.range.count, Data(SHA256.hash(data: bytes)) == page.storedSHA256
        else { throw EarthAssetError.integrityMismatch }
        let data = switch page.codec
        {
            case .verbatim: bytes
            case .lzfse: try EarthCompactCodec.expand(bytes, count: page.decodedByteCount)
        }
        let result = try level.decode(data, city: city, id: regionID)
        guard EarthCompactIndex.meshOrder(result) == page.meshOrder else { throw EarthCompactError.meshOrderMismatch }
        return result
    }
}
