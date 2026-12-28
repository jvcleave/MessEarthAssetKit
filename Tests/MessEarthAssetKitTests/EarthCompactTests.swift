import CryptoKit
import Foundation
import MessEarthAssetKit
import Testing

private typealias Compact = EarthCompactCatalog

private func hash(_ bytes: Data) -> Data
{ Data(SHA256.hash(data: bytes)) }

private func word(_ value: Int) -> Data
{ withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) } }

private func seal(_ body: Data) -> Data
{ body + hash(body) }

private struct Sample
{
    let manifest: Data
    let pages: [Data]

    init(partial: Bool = false, change: (inout Data) -> Void = { _ in }) throws
    {
        var source = try ReferencePackage()
        let original = try EarthAssetCatalog(manifestData: source.manifest())
        var regions: [EarthAssetCatalog.Region] = []
        var data: [Data] = []
        for region in original.manifest.regions
        {
            let overview = try source.page(original, region.id, .overview).bytes
            var native = try source.page(original, region.id, .detail).bytes
            var distant = native
            var medium = native
            // Different texture bytes make swapped refinements observable.
            distant[284] = 12
            medium[284] = 34
            if region.id == 2 { change(&native) }
            regions.append(.init(
                id: region.id,
                bounds: region.bounds,
                sourceSHA256: region.sourceSHA256,
                overviewErrorMeters: region.overviewErrorMeters,
                overview: overview,
                detail: native,
                intermediate: .init(id: region.id, distant: distant, medium: medium)
            ))
            data += [overview, distant, medium, native]
        }
        pages = data
        manifest = try EarthAssetCatalog.encode(
            sourceSHA256: original.manifest.sourceSHA256,
            coversEntireSource: !partial,
            origin: [1.25, -2.5, 175],
            attributions: original.manifest.attributions,
            overviewTriangleFraction: 0.5,
            maximumErrorMeters: 0.1,
            overviewTextureDimension: 64,
            regions: regions,
            expandedCity: partial
        )
    }

    func page(_ id: Int, _ level: Compact.Level) -> Data
    { pages[(id - 1) * 4 + level.rawValue] }

    func encode(
        storage: EarthCompactWriter.Storage = .automatic,
        metadata: Data? = nil,
        thumbnail: Data? = nil
    ) throws -> (manifest: Data, pack: Data)
    {
        var pack = Data()
        let data = try EarthCompactWriter.encode(
            cityManifest: manifest,
            previewMetadata: metadata,
            thumbnail: thumbnail,
            storage: storage,
            read: page
        )
        { name, offset, bytes in
            #expect(name == "compact-0.bin")
            #expect(offset == pack.count)
            pack.append(bytes)
        }
        return (data, pack)
    }

    // Assemble the wire bytes independently of both Compact types.
    func reference(city: Data? = nil) -> Data
    {
        let json = city ?? manifest
        var body = Data("MESSCOMP".utf8) + word(1) + word(2) + word(json.count) + word(0) + json
        var offset = 0
        for (index, bytes) in pages.enumerated()
        {
            if index % 4 == 0 { body.append(hash(word(0) + word(1))) }
            for field in [index / 4 + 1, index % 4, 0, offset, bytes.count, bytes.count, 0]
            {
                body.append(word(field))
            }
            body.append(hash(bytes))
            offset += bytes.count
        }
        return seal(body)
    }
}

private func openCompact(_ manifest: Data, thumbnail: Data? = nil) throws -> Compact
{ try Compact(manifestData: manifest, pathExtension: "messearthcompact", thumbnail: thumbnail) }

@Test func compactPreservesEveryLevelAndPreview() throws
{
    for partial in [false, true]
    {
        let sample = try Sample(partial: partial)
        let original = try EarthAssetCatalog(manifestData: sample.manifest)
        let thumbnail = Data([1, 2, 3])
        let preview = try EarthAssetPreview(name: "Adjacent", catalog: original, thumbnail: thumbnail)
        let metadata = try JSONEncoder().encode(preview)
        let encoded = try sample.encode(metadata: metadata, thumbnail: thumbnail)
        let padded = Data([0]) + encoded.manifest
        let compact = try openCompact(padded.dropFirst(), thumbnail: thumbnail)
        #expect(compact.cityManifest == sample.manifest)
        #expect(compact.city.manifest.coversEntireSource == !partial)
        #expect(compact.city.bounds == original.bounds)
        #expect(compact.city.manifest.origin == original.manifest.origin)
        #expect(compact.city.manifest.attributions == original.manifest.attributions)
        #expect(compact.previewMetadata == metadata)
        #expect(compact.preview == preview)
        #expect(compact.packs.count == 1)
        #expect(compact.packs[0].byteCount == encoded.pack.count)
        #expect(encoded.manifest.count == 56 + sample.manifest.count + metadata.count + 2 * 272)
        #expect(encoded.pack.count < 10352)

        // Decode Native before any overview, using a non-zero-based range.
        for id in [2, 1]
        {
            for level in Compact.Level.allCases.reversed()
            {
                let slice = try compact.slice(id, level: level)
                #expect(slice.codec == .lzfse)
                #expect(slice.range.count < slice.decodedByteCount)
                let page = try compact.decode(
                    encoded.pack[slice.range],
                    packByteCount: encoded.pack.count,
                    regionID: id,
                    level: level
                )
                #expect(page.bytes == sample.page(id, level))
                #expect(page.draws.map(\.meshID) == [0, 1])
            }
        }
        #expect(throws: EarthCompactError.invalidPreview) { try openCompact(encoded.manifest) }
        #expect(throws: EarthAssetError.integrityMismatch) { try openCompact(encoded.manifest, thumbnail: Data([4])) }
        #expect(throws: EarthCompactError.invalidPreview) { try sample.encode(thumbnail: thumbnail) }
    }
}

@Test func compactMatchesIndependentVerbatimIndexAndRecord() throws
{
    let sample = try Sample()
    let known = sample.reference()
    let encoded = try sample.encode(storage: .verbatim)
    #expect(encoded.manifest == known)
    #expect(encoded.pack == sample.pages.reduce(Data(), +))
    let catalog = try openCompact(known)
    let slice = try catalog.slice(2, level: .native)
    #expect(slice.codec == .verbatim)
    #expect(slice.range == 9004 ..< 10352)
    let decoded = try catalog.decode(encoded.pack[slice.range], packByteCount: 10352, regionID: 2, level: .native)
    #expect(decoded.bytes == sample.pages[7])
    #expect(slice.decodedSHA256 == "5e51eef05c970c967e726bb726250afc4a04a204774f4e84533c75147501a63a")

    func reopen(_ format: String, _ version: Int, _ digest: String) throws -> Compact
    {
        try Compact(manifestData: known, pathExtension: "messearthcompact", record: .init(
            formatIdentifier: format,
            version: version,
            manifestSHA256: digest
        ))
    }
    _ = try reopen("MESSCOMP", 1, catalog.sha256)
    #expect(throws: EarthCompactError.mismatchedPackage) { try reopen("messearth", 1, catalog.sha256) }
    #expect(throws: EarthCompactError.mismatchedPackage) { try reopen("MESSCOMP", 2, catalog.sha256) }
    #expect(throws: EarthAssetError.integrityMismatch) { try reopen("MESSCOMP", 1, "stale") }
    #expect(throws: EarthCompactError.mismatchedPackage) { try Compact(manifestData: known, pathExtension: "messearth") }
    #expect(throws: EarthAssetError.unsupportedFormat) { try openCompact(sample.manifest) }
    #expect(throws: EarthAssetError.invalidIndex) { try EarthAssetCatalog(manifestData: known) }
    #expect(throws: EarthAssetError.invalidIndex) { try catalog.slice(3, level: .native) }
}

@Test func compactRejectsForgedIndexAndUnsafeNames() throws
{
    let sample = try Sample()
    let reference = sample.reference()
    let first = 24 + sample.manifest.count + 32
    func mutated(_ offset: Int, _ field: Int) throws -> Compact
    {
        var body = reference.dropLast(32)
        body.replaceSubrange(offset ..< offset + 4, with: word(field))
        return try openCompact(seal(body))
    }
    #expect(throws: EarthAssetError.unsupportedFormat) { try mutated(0, 0) }
    #expect(throws: EarthAssetError.unsupportedFormat) { try mutated(8, 2) }
    #expect(throws: EarthAssetError.capacityExceeded) { try mutated(12, 65537) }
    #expect(throws: EarthAssetError.capacityExceeded) { try mutated(16, Int(UInt32.max)) }
    #expect(throws: EarthAssetError.capacityExceeded) { try mutated(20, 16385) }
    #expect(throws: EarthAssetError.invalidIndex) { try mutated(12, 1) }
    #expect(throws: EarthAssetError.invalidIndex) { try mutated(first, 2) }
    #expect(throws: EarthAssetError.invalidIndex) { try mutated(first + 4, 1) }
    #expect(throws: EarthAssetError.invalidIndex) { try mutated(first + 8, 1) }
    #expect(throws: EarthAssetError.invalidIndex) { try mutated(first + 12, Int(UInt32.max)) }
    #expect(throws: EarthAssetError.invalidIndex) { try mutated(first + 60 + 12, 0) }
    #expect(throws: EarthAssetError.capacityExceeded) { try mutated(first + 16, 0) }
    #expect(throws: EarthAssetError.capacityExceeded) { try mutated(first + 16, 67108865) }
    #expect(throws: EarthAssetError.capacityExceeded) { try mutated(first + 20, 67108865) }
    #expect(throws: EarthAssetError.invalidIndex) { try mutated(first + 20, 500) }
    #expect(throws: EarthCompactError.unsupportedCodec) { try mutated(first + 24, 2) }
    #expect(throws: EarthAssetError.invalidIndex) { try openCompact(reference.dropLast()) }
    #expect(throws: EarthAssetError.invalidIndex) { try openCompact(reference + Data([0])) }
    var damaged = reference
    damaged[first] ^= 1
    #expect(throws: EarthAssetError.integrityMismatch) { try openCompact(damaged) }
    let json = String(decoding: sample.manifest, as: UTF8.self)
    let bad = Data(json.replacingOccurrences(of: "overview-1.bin", with: "../outside.bin").utf8)
    #expect(throws: EarthAssetError.invalidIndex) { try openCompact(sample.reference(city: bad)) }
}

@Test func compactChecksPackAndBothDigests() throws
{
    let sample = try Sample()
    let result = try sample.encode()
    let catalog = try openCompact(result.manifest)
    let slice = try catalog.slice(2, level: .native)
    let length = result.pack.count
    let range = result.pack[slice.range]
    for wrong in [length - 1, length + 1]
    {
        #expect(throws: EarthCompactError.invalidPackLength)
        {
            try catalog.decode(range, packByteCount: wrong, regionID: 2, level: .native)
        }
    }
    for wrong in [range.dropLast(), range + Data([0]), Data(count: range.count)]
    {
        #expect(throws: EarthAssetError.integrityMismatch)
        {
            try catalog.decode(wrong, packByteCount: length, regionID: 2, level: .native)
        }
    }

    // Forge a valid stored digest on a different page of the same length.
    var body = sample.reference().dropLast(32)
    let other = sample.pages[6]
    body.replaceSubrange(body.count - 32 ..< body.count, with: hash(other))
    let changed = try openCompact(seal(body))
    #expect(throws: EarthAssetError.integrityMismatch)
    {
        try changed.decode(other, packByteCount: 10352, regionID: 2, level: .native)
    }
}

@Test func compactRejectsTrailingTruncatedAndWrongSizeStreamsWithValidHashes() throws
{
    let sample = try Sample()
    let result = try sample.encode()
    let catalog = try openCompact(result.manifest)
    let slice = try catalog.slice(2, level: .native)
    let saved = Data(result.pack[slice.range])
    func forged(_ stream: Data, adjustment: Int = 0) throws -> EarthAssetPage
    {
        var body = result.manifest.dropLast(32)
        let start = body.count - 60
        body.replaceSubrange(start + 16 ..< start + 20, with: word(stream.count))
        body.replaceSubrange(start + 28 ..< body.count, with: hash(stream))
        if adjustment != 0
        {
            let length = 1348 + adjustment
            body.replaceSubrange(start + 20 ..< start + 24, with: word(length))
            let key = Data("\"byteCount\":1348,\"name\":\"detail-2.bin\"".utf8)
            let location = try #require(body.range(of: key))
            body.replaceSubrange(location, with: Data("\"byteCount\":\(length),\"name\":\"detail-2.bin\"".utf8))
        }
        let changed = try openCompact(seal(body))
        return try changed.decode(stream, packByteCount: slice.range.lowerBound + stream.count, regionID: 2, level: .native)
    }
    #expect(throws: EarthCompactError.invalidStream) { try forged(saved + Data([0])) }
    #expect(throws: EarthCompactError.invalidStream) { try forged(saved + saved) }
    #expect(throws: EarthCompactError.invalidStream) { try forged(saved + Data("bvx$".utf8)) }
    #expect(throws: EarthCompactError.invalidStream) { try forged(saved.dropLast()) }
    #expect(throws: EarthCompactError.invalidStream) { try forged(Data(count: saved.count)) }
    #expect(throws: EarthCompactError.invalidStream) { try forged(saved, adjustment: -4) }
    #expect(throws: EarthCompactError.invalidStream) { try forged(saved, adjustment: 4) }
}

@Test func compactChecksRegionAndMeshOrderIndependentlyOfHashes() throws
{
    for reorder in [true, false]
    {
        let sample = try Sample
        { page in
            if reorder
            {
                // Swap draw IDs while retaining two unique, otherwise valid draws.
                page[16] = 1
                page[300] = 0
            }
            else { page[4] = 1 }
        }
        let catalog = try openCompact(sample.reference())
        func decode() throws -> EarthAssetPage
        { try catalog.decode(sample.pages[7], packByteCount: 10352, regionID: 2, level: .native) }
        if reorder
        {
            #expect(throws: EarthCompactError.meshOrderMismatch) { try decode() }
            #expect(throws: EarthCompactError.meshOrderMismatch) { try sample.encode() }
        }
        else
        {
            #expect(throws: EarthAssetError.invalidPage) { try decode() }
            #expect(throws: EarthAssetError.invalidPage) { try sample.encode() }
        }
    }
}

@Test func compactWriteStopsAtFirstFailure() throws
{
    enum Failure: Error, Equatable { case full }
    let sample = try Sample()
    var writes = 0
    #expect(throws: Failure.full)
    {
        try EarthCompactWriter.encode(cityManifest: sample.manifest, read: sample.page)
        { _, _, _ in
            writes += 1
            if writes == 2 { throw Failure.full }
        }
    }
    #expect(writes == 2)
}

@Test func compactLargeTexturedPageUsesMultipleBlocks() throws
{
    let positions: [SIMD3<Float>] = [[0, 0, 0], [1, 0, 0], [0, 1, 0]]
    func triangle(_ level: EarthAssetCatalog.Level, side: Int) throws -> Data
    {
        var writer = try EarthAssetPageWriter(regionID: 77, level: level)
        // Enough distinct runs to exercise multi-block LZFSE and a v4-only page.
        var pixels = Data(count: side * side * 4)
        pixels.withUnsafeMutableBytes
        { (raw: UnsafeMutableRawBufferPointer) in
            for index in 0 ..< side * side
            {
                raw.storeBytes(of: UInt32(index / 3).littleEndian, toByteOffset: index * 4, as: UInt32.self)
            }
        }
        try writer.append(
            meshID: 4,
            baseColor: .one,
            isDoubleSided: false,
            width: side,
            height: side,
            pixels: pixels,
            sampler: .init(wrapS: .clamp, wrapT: .clamp, mip: .none, nearestMagnification: false, nearestMinification: false),
            indices: [0, 1, 2],
            vertexCount: 3
        ) { (positions[$0], .zero, .one) }
        return try writer.finish()
    }
    let pages = try [triangle(.overview, side: 1), triangle(.detail, side: 32),
                     triangle(.detail, side: 256), triangle(.detail, side: 1536)]
    let digest = String(repeating: "c", count: 64)
    let region = EarthAssetCatalog.Region(
        id: 77,
        bounds: .init(minimum: .zero, maximum: [1, 1, 0]),
        sourceSHA256: digest,
        overviewErrorMeters: 0,
        overview: pages[0],
        detail: pages[3],
        intermediate: .init(id: 77, distant: pages[1], medium: pages[2])
    )
    let city = try EarthAssetCatalog.encode(
        sourceSHA256: digest,
        coversEntireSource: true,
        origin: .zero,
        attributions: ["Synthetic"],
        overviewTriangleFraction: 1,
        maximumErrorMeters: 0,
        overviewTextureDimension: 64,
        regions: [region],
        expandedCity: true
    )
    var pack = Data()
    let manifest = try EarthCompactWriter.encode(cityManifest: city, read: { _, level in pages[level.rawValue] })
    {
        _, _, bytes in pack.append(bytes)
    }
    let catalog = try openCompact(manifest)
    let native = try catalog.slice(77, level: .native)
    #expect(native.decodedByteCount > EarthAssetCatalog.maximumCityPageBytes)
    #expect(native.codec == .lzfse)
    let page = try catalog.decode(pack[native.range], packByteCount: pack.count, regionID: 77, level: .native)
    #expect(page.bytes == pages[3])
}

@Test func compactPackBoundaryUsesExactRemainingSpace() throws
{
    // Stand-in descriptors exercise the 64 MiB boundary without allocating a pack.
    let sample = try Sample(partial: true)
    let limit = 64 * 1024 * 1024
    for spill in [0, 4]
    {
        let size = limit - 9004 + spill
        let json = String(decoding: sample.manifest, as: UTF8.self).replacingOccurrences(
            of: "\"byteCount\":1348,\"name\":\"detail-2.bin\"",
            with: "\"byteCount\":\(size),\"name\":\"detail-2.bin\""
        )
        var body = sample.reference(city: Data(json.utf8)).dropLast(32)
        let start = body.count - 60
        body.replaceSubrange(start + 16 ..< start + 24, with: word(size) + word(size))
        if spill > 0
        {
            #expect(throws: EarthAssetError.invalidIndex) { try openCompact(seal(body)) }
            body.replaceSubrange(start + 8 ..< start + 16, with: word(1) + word(0))
        }
        let catalog = try openCompact(seal(body))
        let slice = try catalog.slice(2, level: .native)
        #expect(catalog.packs.map(\.byteCount) == (spill == 0 ? [limit] : [9004, size]))
        #expect(catalog.packs[slice.pack].name == (spill == 0 ? "compact-0.bin" : "compact-1.bin"))
        #expect(slice.range.lowerBound == (spill == 0 ? 9004 : 0))
    }
}

@Test func compactStoresIncompressiblePageVerbatim() throws
{
    let sample = try Sample
    { page in
        // Replace the first draw's 2 x 2 texels with deterministic noise.
        var state: UInt32 = 1234567
        var pixels = Data(count: 512 * 512 * 4)
        pixels.withUnsafeMutableBytes
        { (bytes: UnsafeMutableRawBufferPointer) in
            for offset in stride(from: 0, to: bytes.count, by: 4)
            {
                state ^= state << 13
                state ^= state >> 17
                state ^= state << 5
                bytes.storeBytes(of: state.littleEndian, toByteOffset: offset, as: UInt32.self)
            }
        }
        page.replaceSubrange(28 ..< 36, with: word(512) + word(512))
        page.replaceSubrange(284 ..< 300, with: pixels)
    }
    let result = try sample.encode()
    let catalog = try openCompact(result.manifest)
    let slice = try catalog.slice(2, level: .native)
    #expect(slice.codec == .verbatim)
    let page = try catalog.decode(result.pack[slice.range], packByteCount: result.pack.count, regionID: 2, level: .native)
    #expect(page.bytes == sample.pages[7])
}

@Test func pathResourcesRequireACompleteStandardCityAndBoundedVerifiedReads() throws
{
    let source = try Sample()
    let city = try EarthAssetCatalog(manifestData: source.manifest)
    #expect(try city.readPaths { _, _ in Issue.record("No resource declared"); return Data() } == nil)
    let json = """
    {"formatVersion":1,"assetReference":"9875d50139fbd04999600ec3fcacac8fac310d0343f9325531770ae0c6862e18",
    "geographicOrigin":{"latitude":1.25,"longitude":-2.5,"ellipsoidHeight":175},
    "pathToAsset":[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1],
    "paths":[{"id":"ACC106D8-CCEC-4873-9A98-324A0A101010","name":"West","positions":[[0,12,-1],[2,12,-3]]}]}
    """
    let paths = Data(json.utf8)
    let encoded = try city.manifestAddingPaths(paths)
    let updated = try EarthAssetCatalog(manifestData: encoded)
    let file = try #require(updated.manifest.paths)
    #expect(file.name == "paths.json" && file.byteCount == paths.count)
    #expect(file.sha256 == hash(paths).map { String(format: "%02x", $0) }.joined())
    #expect(updated.sha256 != city.sha256)
    let bytes = try updated.readPaths
    { name, limit in
        #expect(name == "paths.json" && limit == paths.count)
        return paths
    }
    #expect(bytes == paths)
    let routes = try updated.readPathResource { _, _ in paths }
    #expect(routes?.collection.paths.first?.positions == [[0, 12, -1], [2, 12, -3]])
    let collapsed = Data(json.replacingOccurrences(of: "[2,12,-3]", with: "[0,12,-1]").utf8)
    #expect(throws: EarthAssetError.invalidIndex) { try city.manifestAddingPaths(collapsed) }
    #expect(throws: EarthAssetError.integrityMismatch) { try updated.readPaths { _, _ in paths.dropLast() } }
    #expect(throws: EarthAssetError.integrityMismatch) { try updated.readPaths { _, _ in Data(count: paths.count) } }
    #expect(throws: EarthAssetError.invalidIndex) { try updated.manifestAddingPaths(paths) }
    let utf16 = try #require(json.data(using: .utf16LittleEndian))
    #expect(throws: EarthAssetError.invalidIndex) { try city.manifestAddingPaths(utf16) }
    #expect(throws: EarthAssetError.invalidIndex) { try city.manifestAddingPaths(Data(json.replacingOccurrences(of: "175", with: "178").utf8)) }
    #expect(throws: EarthAssetError.capacityExceeded) { try city.manifestAddingPaths(Data(count: EarthAssetCatalog.maximumPathBytes + 1)) }
    var base = try ReferencePackage()
    let ordinary = try EarthAssetCatalog(manifestData: base.manifest())
    let part = try EarthAssetCatalog(manifestData: Sample(partial: true).manifest)
    for unsupported in [ordinary, part]
    {
        #expect(throws: EarthAssetError.unsupportedFormat) { try unsupported.manifestAddingPaths(paths) }
    }
    #expect(throws: EarthAssetError.unsupportedFormat)
    {
        try EarthCompactWriter.encode(
            cityManifest: encoded,
            read: { _, _ in Issue.record("Unexpected read"); return Data() },
            write: { _, _, _ in Issue.record("Unexpected write") }
        )
    }
    var root = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    root["version"] = 4
    let expanded = try EarthAssetCatalog(manifestData: JSONSerialization.data(withJSONObject: root))
    #expect(try expanded.readPaths { _, _ in paths } == paths)
    let valid = try #require(root["paths"] as? [String: Any])
    for (key, value) in ["name": "../paths.json", "sha256": "abc", "byteCount": 0, "unknown": 1] as [String: Any]
    {
        var descriptor = valid
        descriptor[key] = value
        root["paths"] = descriptor
        #expect(throws: EarthAssetError.invalidIndex) { try EarthAssetCatalog(manifestData: JSONSerialization.data(withJSONObject: root)) }
    }
    root["paths"] = NSNull()
    #expect(throws: EarthAssetError.invalidIndex) { try EarthAssetCatalog(manifestData: JSONSerialization.data(withJSONObject: root)) }
}
