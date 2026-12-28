import Foundation

/// Geometry only, in the asset's east/up/south meter frame. No camera settings
/// or directions-provider records are part of this resource.
public struct EarthExportPathCollection: Equatable, Sendable, Encodable
{
    public struct Origin: Codable, Equatable, Sendable
    {
        public let latitude: Double
        public let longitude: Double
        public let ellipsoidHeight: Double

        public init(latitude: Double, longitude: Double, ellipsoidHeight: Double = 0)
        {
            self.latitude = latitude
            self.longitude = longitude
            self.ellipsoidHeight = ellipsoidHeight
        }
    }

    public struct Path: Equatable, Sendable, Encodable
    {
        public let id: UUID
        public let name: String
        public let positions: [SIMD3<Double>]

        public init(id: UUID, name: String, positions: [SIMD3<Double>])
        {
            self.id = id
            self.name = name
            self.positions = positions
        }
    }

    public static let maximumBytes = 8 * 1024 * 1024
    public static let maximumPoints = 100000
    public let formatVersion = 1
    public let assetReference: String
    public let geographicOrigin: Origin
    public let pathToAsset: [Double] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
    public let paths: [Path]

    public init(assetReference: String, geographicOrigin: Origin, paths: [Path])
    {
        self.assetReference = assetReference
        self.geographicOrigin = geographicOrigin
        self.paths = paths
    }

    public enum Issue: LocalizedError, Equatable, Sendable
    {
        case invalid, tooLarge, unsupported, outsideCapture

        public var errorDescription: String?
        {
            switch self
            {
                case .invalid: "The path collection is invalid or belongs to a different asset."
                case .tooLarge: "The selected paths exceed the export limit. Select fewer paths."
                case .unsupported: "This export cannot include paths. Deselect them or change the export format."
                case .outsideCapture: "The path leaves the captured area."
            }
        }
    }

    public func validate(assetReference expected: String, origin: Origin) throws
    {
        guard assetReference == expected, assetReference.utf8.count == 64,
              assetReference.utf8.allSatisfy({ (48 ... 57).contains($0) || (97 ... 102).contains($0) }),
              geographicOrigin == origin, (-90 ... 90).contains(origin.latitude),
              (-180 ... 180).contains(origin.longitude), origin.ellipsoidHeight.isFinite, !paths.isEmpty else { throw Issue.invalid }
        var ids = Set<UUID>()
        var names = Set<String>()
        var remaining = Self.maximumPoints
        for path in paths
        {
            try Task.checkCancellation()
            guard path.positions.count <= remaining else { throw Issue.tooLarge }
            remaining -= path.positions.count
            guard ids.insert(path.id).inserted, !path.name.isEmpty, path.name.utf8.count <= 512,
                  path.name == path.name.trimmingCharacters(in: .whitespacesAndNewlines),
                  path.name.rangeOfCharacter(from: .controlCharacters) == nil,
                  names.insert(path.name.lowercased()).inserted,
                  var previous = path.positions.first else { throw Issue.invalid }
            var length = 0.0
            for point in path.positions
            {
                guard point.x.isFinite, point.y.isFinite, point.z.isFinite else { throw Issue.invalid }
                length += hypot(hypot(point.x - previous.x, point.y - previous.y), point.z - previous.z)
                previous = point
            }
            guard length.isFinite, length > 0 else { throw Issue.invalid }
        }
    }

    public func encoded() throws -> Data
    {
        try validate(assetReference: assetReference, origin: geographicOrigin)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(self)
        guard bytes.count <= Self.maximumBytes else { throw Issue.tooLarge }
        return bytes
    }

    public static func read(_ data: Data, assetReference: String, origin: Origin) throws -> Self
    {
        guard data.count <= maximumBytes else { throw Issue.tooLarge }
        try Task.checkCancellation()
        // JSONDecoder also recognizes UTF-16/32. A literal NUL cannot
        // occur in UTF-8 JSON, even in strings (where it must be escaped).
        guard !data.contains(0), String(validating: data, as: UTF8.self) != nil else { throw Issue.invalid }
        do
        {
            let payload = try JSONDecoder().decode(Payload.self, from: data)
            let result = Self(assetReference: payload.assetReference, geographicOrigin: payload.geographicOrigin, paths: payload.paths)
            guard payload.formatVersion == result.formatVersion, payload.pathToAsset == result.pathToAsset else { throw Issue.invalid }
            try result.validate(assetReference: assetReference, origin: origin)
            return result
        }
        catch is CancellationError { throw CancellationError() }
        catch let issue as Issue { throw issue }
        catch { throw Issue.invalid }
    }

    // Restrict the wire fields, including nested objects, and check cumulative
    // counts before allocating position arrays. Never forward private extras.
    private struct Payload: Decodable
    {
        let formatVersion: Int
        let assetReference: String
        let geographicOrigin: Origin
        let pathToAsset: [Double]
        let paths: [Path]

        enum Keys: CodingKey { case formatVersion, assetReference, geographicOrigin, pathToAsset, paths }
        enum Entry: CodingKey { case id, name, positions }

        init(from decoder: any Decoder) throws
        {
            try EarthPathFields.check(decoder, ["formatVersion", "assetReference", "geographicOrigin", "pathToAsset", "paths"])
            let root = try decoder.container(keyedBy: Keys.self)
            formatVersion = try root.decode(Int.self, forKey: .formatVersion)
            assetReference = try root.decode(String.self, forKey: .assetReference)
            let frame = try root.superDecoder(forKey: .geographicOrigin)
            try EarthPathFields.check(frame, ["latitude", "longitude", "ellipsoidHeight"])
            geographicOrigin = try Origin(from: frame)
            guard try root.nestedUnkeyedContainer(forKey: .pathToAsset).count == 16 else { throw Issue.invalid }
            pathToAsset = try root.decode([Double].self, forKey: .pathToAsset)
            var routes = try root.nestedUnkeyedContainer(forKey: .paths)
            var result: [Path] = []
            var remaining = maximumPoints
            while !routes.isAtEnd
            {
                try Task.checkCancellation()
                let route = try routes.superDecoder()
                try EarthPathFields.check(route, ["id", "name", "positions"])
                let fields = try route.container(keyedBy: Entry.self)
                var points = try fields.nestedUnkeyedContainer(forKey: .positions)
                guard let count = points.count, count >= 2 else { throw Issue.invalid }
                guard count <= remaining else { throw Issue.tooLarge }
                remaining -= count
                var positions: [SIMD3<Double>] = []
                positions.reserveCapacity(count)
                while !points.isAtEnd
                {
                    if positions.count.isMultiple(of: 1024) { try Task.checkCancellation() }
                    var xyz = try points.nestedUnkeyedContainer()
                    guard xyz.count == 3 else { throw Issue.invalid }
                    try positions.append(SIMD3(xyz.decode(Double.self), xyz.decode(Double.self), xyz.decode(Double.self)))
                }
                try result.append(Path(id: fields.decode(UUID.self, forKey: .id), name: fields.decode(String.self, forKey: .name), positions: positions))
            }
            paths = result
        }
    }
}

struct EarthPathFields: CodingKey
{
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }

    static func check(_ decoder: any Decoder, _ expected: Set<String>) throws
    {
        let fields = try decoder.container(keyedBy: Self.self)
        guard Set(fields.allKeys.map(\.stringValue)) == expected else { throw EarthExportPathCollection.Issue.invalid }
    }
}
