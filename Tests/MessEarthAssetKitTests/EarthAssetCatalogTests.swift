import CryptoKit
import Foundation
import MessEarthAssetKit
import Testing

struct ReferencePackage
{
    private let root: URL
    private(set) var requests: [String] = []
    private(set) var byteCount = 0

    init() throws
    {
        let fixtures = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        root = fixtures.appendingPathComponent("Adjacent.messearth")
    }

    mutating func read(_ name: String, maximum: Int) throws -> Data
    {
        let input = try FileHandle(forReadingFrom: root.appendingPathComponent(name))
        defer { try? input.close() }
        let data = try input.read(upToCount: maximum + 1) ?? Data()
        guard data.count <= maximum else { throw EarthAssetError.capacityExceeded }
        requests.append(name)
        byteCount += data.count
        return data
    }

    mutating func manifest() throws -> Data
    { try read(EarthAssetCatalog.manifestName, maximum: EarthAssetCatalog.maximumManifestBytes) }

    mutating func page(_ catalog: EarthAssetCatalog, _ id: Int, _ level: EarthAssetCatalog.Level) throws -> EarthAssetPage
    {
        let file = try catalog.region(id).file(level)
        let data = try read(file.name, maximum: file.byteCount)
        return try catalog.decode(data, regionID: id, level: level)
    }
}

@Test func overviewAndDetailUseIndependentReads() throws
{
    var source = try ReferencePackage()
    let catalog = try EarthAssetCatalog(
        manifestData: source.manifest(),
        expectedSHA256: "cced8af6cf1008d4f02dfae26e40918bcb5e4cc11b450acae9cd2dceee1c4549"
    )
    #expect(catalog.manifest.coversEntireSource)
    #expect(catalog.manifest.attributions == ["MessEarthKit reference fixture"])
    #expect(catalog.manifest.regions.map(\.id) == [1, 2])
    #expect(catalog.bounds == EarthAssetBounds(minimum: [-4, 0.5, -5], maximum: [16, 8.5, -1]))
    #expect(catalog.overviewByteCount == 2264)
    #expect(source.byteCount == 1214)
    let west = try source.page(catalog, 1, .overview)
    let east = try source.page(catalog, 2, .overview)
    #expect(source.requests == ["manifest.json", "overview-1.bin", "overview-2.bin"])
    #expect(source.byteCount == 3478)
    let westDetail = try source.page(catalog, 1, .detail)
    #expect(source.requests == ["manifest.json", "overview-1.bin", "overview-2.bin", "detail-1.bin"])
    #expect(source.byteCount == 4826)
    let eastDetail = try source.page(catalog, 2, .detail)
    #expect(source.requests.last == "detail-2.bin")
    #expect(source.byteCount == 6174)

    for (page, x, detail) in [(west, Float(-4), false), (east, 6, false), (westDetail, -4, true), (eastDetail, 6, true)]
    {
        try #require(page.draws.count == 2)
        let ground = page.draws[0]
        let building = page.draws[1]
        #expect(ground.isDoubleSided && !building.isDoubleSided)
        #expect(ground.sampler == EarthAssetPage.Sampler(wrapS: .clamp, wrapT: .clamp, mip: .none, nearestMagnification: true, nearestMinification: true))
        #expect(building.baseColor == SIMD4<Float>(0.65, 0.72, 0.8, 1))
        #expect(building.sampler == nil && building.pixels.isEmpty)
        let box = page.bytes.subdata(in: building.vertices).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let heights = stride(from: 1, to: box.count, by: 9).map { box[$0] }
        #expect(heights.max() == 8.5)
        #expect(ground.triangleCount == (detail ? 4 : 2))
        let pixels = page.bytes.subdata(in: ground.pixels)
        if detail
        {
            #expect(pixels == Data([255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 0, 255]))
        }
        else { #expect(pixels == Data([128, 128, 64, 255])) }

        // The ground must cover the same rectangle in every combination of levels.
        let values = page.bytes.subdata(in: ground.vertices).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let indices = page.bytes.subdata(in: ground.indices).withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
        var corners = Set<SIMD2<Float>>()
        var area: Float = 0
        for i in stride(from: 0, to: indices.count, by: 3)
        {
            var triangle: [SIMD2<Float>] = []
            for j in i ..< i + 3
            {
                let start = Int(indices[j]) * 9
                let point = SIMD2(values[start], values[start + 2])
                triangle.append(point)
                #expect(values[start + 1] == 0.5)
                #expect(values[start + 3] == (point.x - x) / 10)
                #expect(values[start + 4] == (point.y + 5) / 4)
                if point.x == x || point.x == x + 10 { corners.insert(point) }
            }
            let ab = triangle[1] - triangle[0]
            let ac = triangle[2] - triangle[0]
            let signed = ab.y * ac.x - ab.x * ac.y
            #expect(signed > 0)
            area += signed / 2
        }
        #expect(area == 40)
        #expect(corners == Set([SIMD2(x, -5), SIMD2(x, -1), SIMD2(x + 10, -5), SIMD2(x + 10, -1)]))
    }
}

@Test func invalidManifestCannotSelectFiles() throws
{
    var source = try ReferencePackage()
    let bytes = try source.manifest()
    #expect(throws: EarthAssetError.integrityMismatch) { try EarthAssetCatalog(manifestData: bytes, expectedSHA256: String(repeating: "0", count: 64)) }
    #expect(throws: EarthAssetError.capacityExceeded) { try EarthAssetCatalog(manifestData: Data(count: EarthAssetCatalog.maximumManifestBytes + 1)) }
    let original = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    func changed(_ edit: (inout [String: Any], inout [[String: Any]]) -> Void) throws -> Data
    {
        var manifest = original
        var regions = try #require(manifest["regions"] as? [[String: Any]])
        edit(&manifest, &regions)
        manifest["regions"] = regions
        return try JSONSerialization.data(withJSONObject: manifest)
    }
    let future = try changed { manifest, _ in manifest["version"] = 2 }
    #expect(throws: EarthAssetError.unsupportedFormat) { try EarthAssetCatalog(manifestData: future) }
    let duplicate = try changed { _, regions in regions.append(regions[0]) }
    let cycle = try changed { _, regions in regions[0]["parentID"] = 1 }
    let escape = try changed
    { _, regions in
        var file = regions[0]["detail"] as? [String: Any] ?? [:]
        file["name"] = "../detail-1.bin"
        regions[0]["detail"] = file
    }
    for invalid in [duplicate, cycle, escape]
    { #expect(throws: EarthAssetError.invalidIndex) { try EarthAssetCatalog(manifestData: invalid) } }
    #expect(source.requests == ["manifest.json"])
}

@Test func neighborhoodValidatesEachLevelAndTheUnionBeforeUse() throws
{
    var source = try ReferencePackage()
    let original = try EarthAssetCatalog(manifestData: source.manifest()).manifest
    let region = try #require(original.regions.first)
    func variant(_ bounds: EarthAssetBounds, id: Int = 1) throws -> EarthAssetCatalog
    {
        let bytes = try EarthAssetCatalog.encode(
            sourceSHA256: original.sourceSHA256,
            coversEntireSource: true,
            origin: original.origin,
            attributions: original.attributions,
            overviewTriangleFraction: 0.5,
            maximumErrorMeters: 0.1,
            overviewTextureDimension: 1,
            regions: original.regions,
            optimizedOverview: .init(detailTextureDimension: 2, sourceTriangleCount: 40),
            neighborhood: .init(
                regionID: id,
                detailSourceSHA256: region.sourceSHA256,
                overviewBounds: bounds,
                detailBounds: region.bounds,
                overviewRequestMeters: 16,
                detailRequestMeters: 4
            )
        )
        return try EarthAssetCatalog(manifestData: bytes)
    }
    let valid = try variant(region.bounds)
    #expect(valid.manifest.version == 2)
    _ = try source.page(valid, 1, .overview)
    _ = try source.page(valid, 1, .detail)
    #expect(throws: EarthAssetError.invalidIndex) { try variant(region.bounds, id: 2) }
    #expect(throws: EarthAssetError.invalidIndex) { try variant(region.bounds, id: 3) }
    #expect(throws: EarthAssetError.invalidIndex) { try variant(.init(minimum: [-5, 0, -5], maximum: region.bounds.maximum)) }
    let shrunk = try variant(.init(minimum: [-3, 0.5, -5], maximum: region.bounds.maximum))
    #expect(throws: EarthAssetError.invalidPage) { try source.page(shrunk, 1, .overview) }
}

@Test func cityRangesPreserveRegionIdentityAndRejectIncompleteCoverage() throws
{
    var source = try ReferencePackage()
    let original = try EarthAssetCatalog(manifestData: source.manifest())
    var regions: [EarthAssetCatalog.Region] = []
    var packed = Data()
    for entry in original.manifest.regions
    {
        let base = try source.page(original, entry.id, .overview).bytes
        let detail = try source.page(original, entry.id, .detail).bytes
        regions.append(.init(
            id: entry.id,
            bounds: entry.bounds,
            sourceSHA256: entry.sourceSHA256,
            overviewErrorMeters: 0,
            overview: base,
            detail: detail,
            intermediate: .init(id: entry.id, distant: detail, medium: detail)
        ))
        for _ in 0 ..< 3 { packed.append(detail) }
    }
    func make(_ records: [EarthAssetCatalog.Region], expanded: Bool = false, complete: Bool = true) throws -> EarthAssetCatalog
    {
        let bytes = try EarthAssetCatalog.encode(
            sourceSHA256: original.manifest.sourceSHA256,
            coversEntireSource: complete,
            origin: original.manifest.origin,
            attributions: [],
            overviewTriangleFraction: 0.5,
            maximumErrorMeters: 1,
            overviewTextureDimension: 64,
            regions: records,
            expandedCity: expanded
        )
        return try EarthAssetCatalog(manifestData: bytes)
    }
    let catalog = try make(regions)
    #expect(throws: EarthAssetError.invalidIndex) { try make([regions[0]], complete: false) }
    let part = try make([regions[0]], expanded: true, complete: false)
    #expect(part.manifest.version == 4)
    #expect(!part.manifest.coversEntireSource)
    let native = try part.slice(1, level: .native)
    let pageBytes = packed[native.range]
    #expect(try part.decode(pageBytes, regionID: 1, refinement: .native).draws.count == 2)
    var bad = Data(pageBytes)
    bad[4] = 2
    let mismatched = EarthAssetCatalog.Region(
        id: 1, bounds: regions[0].bounds, sourceSHA256: regions[0].sourceSHA256,
        overviewErrorMeters: 0, overview: try source.page(original, 1, .overview).bytes,
        detail: bad, intermediate: regions[0].intermediate
    )
    let wrongID = try make([mismatched], expanded: true)
    #expect(throws: EarthAssetError.invalidPage) { try wrongID.decode(bad, regionID: 1, refinement: .native) }
    #expect(catalog.manifest.version == 3)
    #expect(catalog.packs.count == 1)
    #expect(catalog.packs.first?.byteCount == packed.count)
    let page = try catalog.slice(2, level: .medium)
    #expect(page.range == (4 * 1348) ..< (5 * 1348))
    let bytes = packed[page.range]
    #expect(bytes.startIndex != 0)
    let base = try source.page(catalog, 2, .overview)
    let refined = try catalog.decode(bytes, regionID: 2, refinement: .medium)
    #expect(base.draws.map(\.meshID) == refined.draws.map(\.meshID))
    let pixels = try #require(refined.draws.first?.pixels)
    let start = bytes.startIndex
    #expect(bytes[(start + pixels.lowerBound) ..< (start + pixels.upperBound)] == Data([255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 0, 255]))
    #expect(throws: EarthAssetError.integrityMismatch) { try catalog.decode(bytes, regionID: 1, refinement: .medium) }
    #expect(throws: EarthAssetError.invalidIndex) { try make([regions[0], original.manifest.regions[1]]) }
    #expect(throws: EarthAssetError.invalidIndex) { try original.slice(1, level: .native) }
}

@Test func structuralValidationAlsoRunsOnCorrectlyHashedData() throws
{
    var source = try ReferencePackage()
    let manifest = try source.manifest()
    let catalog = try EarthAssetCatalog(manifestData: manifest)
    let page = try source.page(catalog, 1, .detail)
    let draw = try #require(page.draws.first)
    #expect(throws: EarthAssetError.integrityMismatch) { try catalog.decode(page.bytes, regionID: 2, level: .detail) }
    #expect(throws: EarthAssetError.invalidIndex) { try catalog.decode(page.bytes, regionID: 3, level: .detail) }
    func replacing(_ offset: Int, _ word: UInt32) -> Data
    {
        var data = page.bytes
        data.withUnsafeMutableBytes { $0.storeBytes(of: word.littleEndian, toByteOffset: offset, as: UInt32.self) }
        return data
    }
    let corrupt = [
        replacing(4, 2), replacing(8, 0), replacing(20, .max), replacing(28, 16385), replacing(36, 3),
        replacing(draw.vertices.lowerBound, Float.nan.bitPattern), replacing(draw.vertices.lowerBound, Float(100).bitPattern),
        replacing(draw.indices.lowerBound, UInt32(draw.vertexCount)), Data(page.bytes.dropLast()), page.bytes + Data([0]),
    ]
    for data in corrupt
    {
        var json = try #require(JSONSerialization.jsonObject(with: manifest) as? [String: Any])
        var regions = try #require(json["regions"] as? [[String: Any]])
        var file = try #require(regions[0]["detail"] as? [String: Any])
        file["sha256"] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        file["byteCount"] = data.count
        regions[0]["detail"] = file
        json["regions"] = regions
        let changed = try EarthAssetCatalog(manifestData: JSONSerialization.data(withJSONObject: json))
        #expect(throws: EarthAssetError.invalidPage) { try changed.decode(data, regionID: 1, level: .detail) }
    }
}
