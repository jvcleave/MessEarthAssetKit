import Foundation

/// Verified slices into a single immutable page. Offsets are bytes relative
/// to the start of the supplied Data, including when that Data is a slice.
public struct EarthAssetPage: Sendable
{
    public static let vertexStride = 36
    static let magic: UInt32 = 0x31524145 // EAR1
    static let maximumDraws = 65536

    public struct Sampler: Equatable, Sendable
    {
        public enum Wrap: UInt32, Sendable { case clamp, repeatTexture, mirroredRepeat }
        public enum Mip: UInt32, Sendable { case none, nearest, linear }
        public let wrapS: Wrap
        public let wrapT: Wrap
        public let mip: Mip
        public let nearestMagnification: Bool
        public let nearestMinification: Bool

        public init(wrapS: Wrap, wrapT: Wrap, mip: Mip, nearestMagnification: Bool, nearestMinification: Bool)
        {
            self.wrapS = wrapS
            self.wrapT = wrapT
            self.mip = mip
            self.nearestMagnification = nearestMagnification
            self.nearestMinification = nearestMinification
        }

        var bits: UInt32
        {
            wrapS.rawValue | (wrapT.rawValue << 2) | (mip.rawValue << 4)
                | (nearestMagnification ? 64 : 0) | (nearestMinification ? 128 : 0)
        }

        init(bits: UInt32) throws
        {
            guard bits < 256, let s = Wrap(rawValue: bits & 3), let t = Wrap(rawValue: (bits >> 2) & 3),
                  let filter = Mip(rawValue: (bits >> 4) & 3) else { throw EarthAssetError.invalidPage }
            self.init(wrapS: s, wrapT: t, mip: filter, nearestMagnification: bits & 64 != 0, nearestMinification: bits & 128 != 0)
        }
    }

    public struct Draw: Sendable
    {
        public let meshID: Int
        public let baseColor: SIMD4<Float>
        public let isDoubleSided: Bool
        public let vertices: Range<Int>
        public let indices: Range<Int>
        public let pixels: Range<Int>
        public let width: Int
        public let height: Int
        public let sampler: Sampler?
        public var vertexCount: Int { vertices.count / EarthAssetPage.vertexStride }
        public var triangleCount: Int { indices.count / 12 }
    }

    public let bytes: Data
    public let draws: [Draw]

    init(bytes: Data, region: EarthAssetCatalog.Region, level: EarthAssetCatalog.Level, maximumDimension: Int, exactBounds: EarthAssetBounds? = nil) throws
    {
        self.bytes = bytes
        draws = try bytes.withUnsafeBytes
        { (raw: UnsafeRawBufferPointer) in
            var cursor = 0
            func take(_ count: Int) throws -> Range<Int>
            {
                guard count >= 0, count <= raw.count - cursor else { throw EarthAssetError.invalidPage }
                let start = cursor
                cursor += count
                return start ..< cursor
            }
            func word(_ offset: Int) -> UInt32
            { UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
            func next() throws -> UInt32 { word(try take(4).lowerBound) }
            guard try next() == Self.magic, try next() == region.id, try next() == level.rawValue
            else { throw EarthAssetError.invalidPage }
            let count = Int(try next())
            guard (1 ... Self.maximumDraws).contains(count) else { throw EarthAssetError.invalidPage }
            var records: [Draw] = []
            var ids: Set<Int> = []
            var minimum = SIMD3<Float>(repeating: .infinity)
            var maximum = SIMD3<Float>(repeating: -.infinity)
            for _ in 0 ..< count
            {
                try Task.checkCancellation()
                let mesh = Int(try next())
                let vertices = Int(try next())
                let indices = Int(try next())
                let width = Int(try next())
                let height = Int(try next())
                let flags = try next()
                guard ids.insert(mesh).inserted, vertices >= 3, indices > 0, indices.isMultiple(of: 3),
                      width <= maximumDimension, height <= maximumDimension, (width == 0) == (height == 0),
                      flags < 512, width > 0 || flags & 255 == 0 else { throw EarthAssetError.invalidPage }
                let sampler = width == 0 ? nil : try Sampler(bits: flags & 255)
                var factor = SIMD4<Float>()
                for i in 0 ..< 4
                {
                    factor[i] = Float(bitPattern: try next())
                    guard (0 ... 1).contains(factor[i]) else { throw EarthAssetError.invalidPage }
                }
                // All lengths originate as UInt32 and the maximum texture side is 16384.
                let positions = try take(vertices * Self.vertexStride)
                let topology = try take(indices * 4)
                let texture = try take(width * height * 4)
                for i in 0 ..< vertices
                {
                    if i.isMultiple(of: 8192) { try Task.checkCancellation() }
                    let offset = positions.lowerBound + i * Self.vertexStride
                    for component in 0 ..< 9
                    {
                        let value = Float(bitPattern: word(offset + component * 4))
                        guard value.isFinite else { throw EarthAssetError.invalidPage }
                        if component < 3
                        {
                            guard value >= region.bounds.minimum[component], value <= region.bounds.maximum[component]
                            else { throw EarthAssetError.invalidPage }
                            minimum[component] = min(minimum[component], value)
                            maximum[component] = max(maximum[component], value)
                        }
                        else if component >= 5, !(0 ... 1).contains(value) { throw EarthAssetError.invalidPage }
                    }
                }
                for offset in stride(from: topology.lowerBound, to: topology.upperBound, by: 4)
                {
                    if offset.isMultiple(of: 65536) { try Task.checkCancellation() }
                    guard word(offset) < vertices else { throw EarthAssetError.invalidPage }
                }
                records.append(Draw(
                    meshID: mesh,
                    baseColor: factor,
                    isDoubleSided: flags & 256 != 0,
                    vertices: positions,
                    indices: topology,
                    pixels: texture,
                    width: width,
                    height: height,
                    sampler: sampler
                ))
            }
            guard cursor == raw.count else { throw EarthAssetError.invalidPage }
            let expected = exactBounds ?? region.bounds
            if level == .detail || exactBounds != nil, minimum != expected.minimum || maximum != expected.maximum
            { throw EarthAssetError.invalidPage }
            return records
        }
    }
}
