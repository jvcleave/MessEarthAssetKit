import CryptoKit
import Foundation

public enum EarthCompactWriter
{
    public enum Storage: Sendable { case automatic, verbatim }

    /// Supply original EAR1 pages in response to each request. Append each
    /// stored page to a new, unpublished pack at exactly the supplied offset.
    /// The returned manifest is complete only after all writes succeed.
    public static func encode(
        cityManifest: Data,
        previewMetadata: Data? = nil,
        thumbnail: Data? = nil,
        storage: Storage = .automatic,
        read: (Int, EarthCompactCatalog.Level) throws -> Data,
        write: (String, Int, Data) throws -> Void
    ) throws -> Data
    {
        try Task.checkCancellation()
        let city = try EarthCompactIndex.city(cityManifest)
        _ = try EarthCompactIndex.preview(metadata: previewMetadata, thumbnail: thumbnail, city: city)
        var manifest = Data(EarthCompactCatalog.formatIdentifier.utf8)
        for word in [EarthCompactCatalog.version, city.manifest.regions.count, cityManifest.count, previewMetadata?.count ?? 0]
        {
            EarthCompactIndex.append(word, to: &manifest)
        }
        manifest.append(cityManifest)
        if let previewMetadata { manifest.append(previewMetadata) }

        var layout = EarthCompactIndex.Layout()
        for region in city.manifest.regions
        {
            var order: Data?
            for level in EarthCompactCatalog.Level.allCases
            {
                try Task.checkCancellation()
                let bytes = try read(region.id, level)
                let page = try level.decode(bytes, city: city, id: region.id)
                let digest = EarthCompactIndex.meshOrder(page)
                if let order
                {
                    guard order == digest else { throw EarthCompactError.meshOrderMismatch }
                }
                else
                {
                    order = digest
                    manifest.append(digest)
                }
                let compressed = storage == .automatic ? try EarthCompactCodec.compress(bytes) : nil
                let codec: EarthCompactCatalog.Codec = compressed == nil ? .verbatim : .lzfse
                let stored = compressed ?? bytes
                let placement = try layout.place(stored.count)
                let offset = placement.range.lowerBound
                for word in [region.id, level.rawValue, placement.pack, offset, stored.count, bytes.count, codec.rawValue]
                {
                    EarthCompactIndex.append(word, to: &manifest)
                }
                manifest.append(contentsOf: SHA256.hash(data: stored))
                try Task.checkCancellation()
                try write(layout.packs[placement.pack].name, offset, stored)
            }
        }
        try Task.checkCancellation()
        manifest.append(contentsOf: SHA256.hash(data: manifest))
        return manifest
    }
}
