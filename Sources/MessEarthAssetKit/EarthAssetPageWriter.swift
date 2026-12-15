import Foundation

/// One region and one level at a time. Source arrays remain with the caller.
public struct EarthAssetPageWriter
{
    private var bytes = Data()
    private let limit: Int
    private var meshIDs: Set<Int> = []

    public init(regionID: Int, level: EarthAssetCatalog.Level, maximumBytes: Int = EarthAssetCatalog.maximumPageBytes) throws
    {
        guard regionID > 0, let id = UInt32(exactly: regionID) else { throw EarthAssetError.invalidIndex }
        limit = min(maximumBytes, EarthAssetCatalog.maximumPageBytes)
        guard limit >= 16 else { throw EarthAssetError.capacityExceeded }
        for value in [EarthAssetPage.magic, id, level.rawValue, 0]
        {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
    }

    public mutating func append(
        meshID: Int,
        baseColor: SIMD4<Float>,
        isDoubleSided: Bool,
        width: Int,
        height: Int,
        pixels: Data,
        sampler: EarthAssetPage.Sampler?,
        indices: [UInt32],
        vertexCount: Int,
        vertex: (Int) -> (position: SIMD3<Float>, uv: SIMD2<Float>, color: SIMD4<Float>)
    ) throws
    {
        try Task.checkCancellation()
        guard let mesh = UInt32(exactly: meshID), !meshIDs.contains(meshID),
              Self.validColor(baseColor), (0 ... 16384).contains(width), (0 ... 16384).contains(height),
              (width == 0) == (height == 0), (width == 0) == (sampler == nil), pixels.count == width * height * 4,
              vertexCount >= 3, !indices.isEmpty, indices.count.isMultiple(of: 3) else { throw EarthAssetError.invalidPage }
        guard meshIDs.count < EarthAssetPage.maximumDraws, vertexCount <= limit / EarthAssetPage.vertexStride,
              indices.count <= limit / 4 else { throw EarthAssetError.capacityExceeded }
        let geometryBytes = 40 + vertexCount * EarthAssetPage.vertexStride + indices.count * 4
        let start = bytes.count
        guard geometryBytes + pixels.count <= limit - start else { throw EarthAssetError.capacityExceeded }
        let flags = (sampler?.bits ?? 0) | (isDoubleSided ? 256 : 0)
        bytes.count += geometryBytes
        do
        {
            try bytes.withUnsafeMutableBytes
            { (raw: UnsafeMutableRawBufferPointer) in
                var offset = start
                func write(_ word: UInt32)
                {
                    raw.storeBytes(of: word.littleEndian, toByteOffset: offset, as: UInt32.self)
                    offset += 4
                }
                write(mesh)
                write(UInt32(vertexCount))
                write(UInt32(indices.count))
                write(UInt32(width))
                write(UInt32(height))
                write(flags)
                for i in 0 ..< 4 { write(baseColor[i].bitPattern) }
                for i in 0 ..< vertexCount
                {
                    if i.isMultiple(of: 8192) { try Task.checkCancellation() }
                    let value = vertex(i)
                    guard value.position.x.isFinite, value.position.y.isFinite, value.position.z.isFinite,
                          value.uv.x.isFinite, value.uv.y.isFinite, Self.validColor(value.color)
                    else { throw EarthAssetError.invalidPage }
                    for axis in 0 ..< 3 { write(value.position[axis].bitPattern) }
                    write(value.uv.x.bitPattern)
                    write(value.uv.y.bitPattern)
                    for channel in 0 ..< 4 { write(value.color[channel].bitPattern) }
                }
                for (ordinal, index) in indices.enumerated()
                {
                    if ordinal.isMultiple(of: 16384) { try Task.checkCancellation() }
                    guard index < vertexCount else { throw EarthAssetError.invalidPage }
                    write(index)
                }
            }
        }
        catch
        {
            bytes.count = start
            throw error
        }
        bytes.append(pixels)
        meshIDs.insert(meshID)
    }

    private static func validColor(_ value: SIMD4<Float>) -> Bool
    {
        (0 ... 1).contains(value.x) && (0 ... 1).contains(value.y)
            && (0 ... 1).contains(value.z) && (0 ... 1).contains(value.w)
    }

    public consuming func finish() throws -> Data
    {
        guard !meshIDs.isEmpty else { throw EarthAssetError.invalidPage }
        let count = UInt32(meshIDs.count).littleEndian
        bytes.withUnsafeMutableBytes { $0.storeBytes(of: count, toByteOffset: 12, as: UInt32.self) }
        return bytes
    }
}
