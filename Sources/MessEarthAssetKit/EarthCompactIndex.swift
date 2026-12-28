import CryptoKit
import Foundation

/// Wire constants and canonical pack placement shared by the reader and writer.
enum EarthCompactIndex
{
    static let headerBytes = 24
    static let digestBytes = 32
    static let regionBytes = digestBytes + 4 * 60

    static func meshOrder(_ page: EarthAssetPage) -> Data
    {
        var ids = Data(capacity: page.draws.count * 4)
        for draw in page.draws { append(draw.meshID, to: &ids) }
        return Data(SHA256.hash(data: ids))
    }

    static func append(_ value: Int, to data: inout Data)
    {
        withUnsafeBytes(of: UInt32(value).littleEndian) { data.append(contentsOf: $0) }
    }

    struct Layout
    {
        private(set) var packs: [EarthCompactCatalog.Pack] = []

        mutating func place(_ length: Int) throws -> (pack: Int, range: Range<Int>)
        {
            let limit = EarthCompactCatalog.maximumPackBytes
            guard (1 ... limit).contains(length) else { throw EarthAssetError.capacityExceeded }
            if packs.isEmpty || (packs.last?.byteCount ?? 0) > limit - length
            {
                guard packs.count < EarthCompactCatalog.maximumRegions * 4 else { throw EarthAssetError.capacityExceeded }
                packs.append(.init(name: "compact-\(packs.count).bin", byteCount: 0))
            }
            let pack = packs.count - 1
            let start = packs[pack].byteCount
            packs[pack].byteCount += length
            return (pack, start ..< start + length)
        }
    }

    struct Cursor
    {
        let bytes: Data
        private var position: Int

        init(_ bytes: Data)
        {
            self.bytes = bytes
            position = bytes.startIndex
        }

        mutating func take(_ count: Int) throws -> Data
        {
            guard count >= 0, count <= bytes.endIndex - position else { throw EarthAssetError.invalidIndex }
            defer { position += count }
            return bytes[position ..< position + count]
        }

        mutating func word() throws -> Int
        {
            let value = try take(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            return Int(UInt32(littleEndian: value))
        }
    }

    // Bound the region table before decoding the embedded descriptors.
    private struct Counts: Decodable
    {
        enum CodingKeys: CodingKey { case regions }
        let regions: Int?

        init(from decoder: Decoder) throws
        {
            let root = try decoder.container(keyedBy: CodingKeys.self)
            regions = try root.nestedUnkeyedContainer(forKey: .regions).count
        }
    }

    static func city(_ bytes: Data, expectedCount: Int? = nil) throws -> EarthAssetCatalog
    {
        guard bytes.count <= EarthAssetCatalog.maximumExpandedManifestBytes else { throw EarthAssetError.capacityExceeded }
        guard let count = try? JSONDecoder().decode(Counts.self, from: bytes).regions,
              count > 0, expectedCount == nil || count == expectedCount else { throw EarthAssetError.invalidIndex }
        guard count <= EarthCompactCatalog.maximumRegions else { throw EarthAssetError.capacityExceeded }
        let catalog = try EarthAssetCatalog(manifestData: bytes)
        guard [3, 4].contains(catalog.manifest.version), catalog.manifest.paths == nil else { throw EarthAssetError.unsupportedFormat }
        return catalog
    }

    static func preview(metadata: Data?, thumbnail: Data?, city: EarthAssetCatalog) throws -> EarthAssetPreview?
    {
        if metadata == nil, thumbnail == nil { return nil }
        guard let metadata, let thumbnail, !metadata.isEmpty else { throw EarthCompactError.invalidPreview }
        do { return try EarthAssetPreview(metadata: metadata, thumbnail: thumbnail, catalog: city) }
        catch let error as EarthAssetError { throw error }
        catch { throw EarthCompactError.invalidPreview }
    }
}
