import Foundation
import MessEarthAssetKit
import Testing

@Test func cityPackRolloverKeepsWholePagesInManifestOrder() throws
{
    // Only lengths affect packing. Stand-in hashes keep this index test small.
    let mib = 1024 * 1024
    func catalog(mediumLength: Int, version: Int = 3, ids: [Int] = [37, 10, 93], overview: Int = 1024) throws -> EarthAssetCatalog
    {
        var source = try ReferencePackage()
        var root = try #require(JSONSerialization.jsonObject(with: source.manifest()) as? [String: Any])
        let prototype = try #require((root["regions"] as? [[String: Any]])?.first)
        root["version"] = version
        root["profile"] = "opaque-unlit-city-rgba8"
        root["overviewTextureDimension"] = 64
        root["regions"] = ids.map
        { id in
            func file(_ name: String, _ length: Int) -> [String: Any]
            {
                ["name": "\(name)-\(id).bin", "byteCount": length,
                 "sha256": String(repeating: name == "overview" ? "a" : "b", count: 64)]
            }
            var region = prototype
            region["id"] = id
            region["overview"] = file("overview", overview)
            region["intermediate"] = [
                "distant": file("distant", 8 * mib),
                "medium": file("medium", id == 93 ? mediumLength : 8 * mib),
            ]
            region["detail"] = file("detail", id == 93 ? 512 : 8 * mib)
            return region
        }
        return try EarthAssetCatalog(manifestData: JSONSerialization.data(withJSONObject: root))
    }
    for remainder in [0, 4]
    {
        let city = try catalog(mediumLength: 8 * mib - remainder)
        #expect(city.packs.map(\.name) == ["levels-0.bin", "levels-1.bin"])
        #expect(city.packs.map(\.byteCount) == [64 * mib - remainder, 512])
        let last = try city.slice(93, level: .medium)
        let next = try city.slice(93, level: .native)
        #expect(last.pack == 0)
        #expect(last.range == (56 * mib) ..< (64 * mib - remainder))
        #expect(next.pack == 1)
        #expect(next.range == 0 ..< 512)
        #expect(next.file.name == "detail-93.bin")
    }
    #expect(throws: EarthAssetError.capacityExceeded) { try catalog(mediumLength: 8 * mib + 4) }
    let ids = Array(100 ... 359)
    let expanded = try catalog(mediumLength: 8 * mib, version: 4, ids: ids, overview: 2 * mib)
    #expect(expanded.overviewByteCount == 520 * mib)
    #expect(expanded.packs.count == 98)
    let last = try expanded.slice(359, level: .native)
    #expect(last.range == (24 * mib) ..< (32 * mib))
    #expect(throws: EarthAssetError.capacityExceeded) { try catalog(mediumLength: 8 * mib, ids: ids) }
    #expect(throws: EarthAssetError.capacityExceeded) { try catalog(mediumLength: 64 * mib + 1, version: 4) }
    let large = try catalog(mediumLength: 64 * mib, version: 4)
    #expect(try large.slice(93, level: .medium).range == 0 ..< (64 * mib))
    #expect(try large.slice(93, level: .native).pack == 2)
    let many = try catalog(mediumLength: 1024, version: 4, ids: Array(1 ... 6000))
    #expect(many.manifest.regions.count == 6000)
    #expect(try many.slice(6000, level: .native).regionID == 6000)
}

@Test func neighborhoodUsesDistinctExtentsAndRejectsInvalidSpacing() throws
{
    var source = try ReferencePackage()
    let catalog = try EarthAssetCatalog(manifestData: source.manifest())
    let manifest = catalog.manifest
    let region = try catalog.region(1)
    let overview = try source.page(catalog, 1, .overview)
    let detail = try source.page(catalog, 1, .detail)
    var shifted = overview.bytes
    shifted.withUnsafeMutableBytes
    { (raw: UnsafeMutableRawBufferPointer) in
        for draw in overview.draws
        {
            for i in stride(from: draw.vertices.lowerBound, to: draw.vertices.upperBound, by: 36)
            {
                let x = raw.loadUnaligned(fromByteOffset: i, as: Float.self)
                raw.storeBytes(of: x + 1, toByteOffset: i, as: Float.self)
            }
        }
    }
    let union = EarthAssetBounds(minimum: [-4, 0.5, -5], maximum: [7, 8.5, -1])
    let shiftedBounds = EarthAssetBounds(minimum: [-3, 0.5, -5], maximum: [7, 8.5, -1])
    func index(_ spacing: Float) throws -> EarthAssetCatalog
    {
        let bytes = try EarthAssetCatalog.encode(
            sourceSHA256: manifest.sourceSHA256, coversEntireSource: true, origin: manifest.origin,
            attributions: manifest.attributions, overviewTriangleFraction: 0.5, maximumErrorMeters: 1,
            overviewTextureDimension: 1,
            regions: [.init(id: 1, bounds: union, sourceSHA256: region.sourceSHA256,
                            overviewErrorMeters: 0, overview: shifted, detail: detail.bytes)],
            optimizedOverview: .init(detailTextureDimension: 2, sourceTriangleCount: 40),
            neighborhood: .init(regionID: 1, detailSourceSHA256: region.sourceSHA256,
                                overviewBounds: shiftedBounds, detailBounds: region.bounds,
                                overviewRequestMeters: 16, detailRequestMeters: spacing)
        )
        return try EarthAssetCatalog(manifestData: bytes)
    }
    let result = try index(4)
    #expect(result.bounds == union)
    _ = try result.decode(shifted, regionID: 1, level: .overview)
    _ = try result.decode(detail.bytes, regionID: 1, level: .detail)
    for spacing: Float in [0, 16, 17]
    {
        #expect(throws: EarthAssetError.invalidIndex) { try index(spacing) }
    }
}

@Test func previewBindsTheManifestAndThumbnailWithoutGeometry() throws
{
    var source = try ReferencePackage()
    let bytes = try source.manifest()
    let catalog = try EarthAssetCatalog(manifestData: bytes)
    // Image decoding belongs to the host. Here only the exact bytes matter.
    let thumbnail = Data([1, 2, 3])
    let record = try EarthAssetPreview(name: "Adjacent", catalog: catalog, thumbnail: thumbnail)
    #expect(record.pageBytes == 4960)
    #expect(record.regionCount == 2)
    let metadata = try JSONEncoder().encode(record)
    let loaded = try EarthAssetPreview(metadata: metadata, thumbnail: thumbnail, catalog: catalog)
    #expect(loaded == record)
    let changed = try EarthAssetCatalog(manifestData: bytes + Data([10]))
    #expect(throws: EarthAssetError.integrityMismatch) {
        try EarthAssetPreview(metadata: metadata, thumbnail: thumbnail, catalog: changed)
    }
    #expect(throws: EarthAssetError.integrityMismatch) {
        try EarthAssetPreview(metadata: metadata, thumbnail: Data([1, 2, 4]), catalog: catalog)
    }
    var stale = try #require(JSONSerialization.jsonObject(with: metadata) as? [String: Any])
    stale["pageBytes"] = 4961
    let forged = try JSONSerialization.data(withJSONObject: stale)
    #expect(throws: EarthAssetError.integrityMismatch) {
        try EarthAssetPreview(metadata: forged, thumbnail: thumbnail, catalog: catalog)
    }
    #expect(source.requests == ["manifest.json"])
}
