import Foundation
import MessEarthAssetKit
import Testing

@Test func writerReproducesEveryReferencePage() throws
{
    var source = try ReferencePackage()
    let catalog = try EarthAssetCatalog(manifestData: source.manifest())
    for id in [1, 2]
    {
        for level in [EarthAssetCatalog.Level.overview, .detail]
        {
            let page = try source.page(catalog, id, level)
            var writer = try EarthAssetPageWriter(regionID: id, level: level, maximumBytes: page.bytes.count)
            for draw in page.draws
            {
                let indices = page.bytes.subdata(in: draw.indices).withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
                let vertices = page.bytes.subdata(in: draw.vertices).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                try writer.append(
                    meshID: draw.meshID, baseColor: draw.baseColor, isDoubleSided: draw.isDoubleSided,
                    width: draw.width, height: draw.height, pixels: page.bytes[draw.pixels],
                    sampler: draw.sampler, indices: indices, vertexCount: draw.vertexCount
                )
                { index in
                    let i = index * 9
                    return (
                        [vertices[i], vertices[i + 1], vertices[i + 2]],
                        [vertices[i + 3], vertices[i + 4]],
                        [vertices[i + 5], vertices[i + 6], vertices[i + 7], vertices[i + 8]]
                    )
                }
            }
            let encoded = try writer.finish()
            #expect(encoded == page.bytes)
        }
    }
}

@Test func invalidDrawDoesNotConsumeSpaceOrReserveItsMeshID() throws
{
    // Exactly two solid triangles fit, including the page header.
    var writer = try EarthAssetPageWriter(regionID: 1, level: .overview, maximumBytes: 336)
    func append(_ id: Int, factor: Float = 1, x: Float = 1, u: Float = 1, red: Float = 1, last: UInt32 = 2) throws
    {
        try writer.append(
            meshID: id, baseColor: [1, 1, 1, factor], isDoubleSided: false,
            width: 0, height: 0, pixels: Data(), sampler: nil,
            indices: [0, 1, last], vertexCount: 3
        )
        { index in
            ([index == 2 ? x : 0, Float(index), 0], [u, 0], [red, 1, 1, 1])
        }
    }
    try append(7)
    #expect(throws: EarthAssetError.invalidPage) { try append(7) }
    #expect(throws: EarthAssetError.invalidPage) { try append(8, factor: 1.01) }
    #expect(throws: EarthAssetError.invalidPage) { try append(8, x: .infinity) }
    #expect(throws: EarthAssetError.invalidPage) { try append(8, u: .nan) }
    #expect(throws: EarthAssetError.invalidPage) { try append(8, red: -0.1) }
    #expect(throws: EarthAssetError.invalidPage) { try append(8, last: 3) }
    try append(8, u: -2)
    #expect(throws: EarthAssetError.capacityExceeded) { try append(9) }
    let bytes = try writer.finish()
    #expect(bytes.count == 336)
    #expect(bytes[12 ..< 16] == Data([2, 0, 0, 0]))
    #expect(bytes[16 ..< 20] == Data([7, 0, 0, 0]))
    #expect(bytes[176 ..< 180] == Data([8, 0, 0, 0]))
}
