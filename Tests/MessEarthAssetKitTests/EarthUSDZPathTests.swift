import Foundation
import MessEarthAssetKit
import Testing

@Test func routeLayerRequiresDeclarationAndRotatedCoverage() throws
{
    let source = String(repeating: "a", count: 64)
    let origin = EarthExportPathCollection.Origin(latitude: 1, longitude: 2)
    let paths = EarthExportPathCollection(assetReference: source, geographicOrigin: origin, paths: [
        .init(id: UUID(), name: "North", positions: [[0, 12, 0], [0, 12, -10]]),
    ])
    let layer = try EarthUSDZPathLayer(paths, widthMeters: 30, depthMeters: 4, rotationDegrees: 90)
    let declaration = String(decoding: try JSONEncoder().encode(layer.descriptor), as: UTF8.self)
    let center = #"{"latitude":1,"longitude":2,"ellipsoidHeight":0}"#
    let metadata = """
    {"paths":\(declaration),"formatVersion":1,"sourceIdentifier":"\(source)",
    "geographicOrigin":\(center),"preparationComplete":true,"coversEntireSource":true,
    "sourceTriangleCount":3,"triangleCount":3,"maximumErrorMeters":0,
    "captureIdentity":{"formatVersion":1,"request":{"center":\(center),
    "widthMeters":30,"depthMeters":4,"rotationDegrees":90}}}
    """
    #expect(try EarthUSDZPathLayer.read(metadata: Data(metadata.utf8), layer: layer.bytes) == paths)
    let northUp = metadata.replacingOccurrences(of: #","rotationDegrees":90"#, with: "")
    #expect(throws: EarthExportPathCollection.Issue.outsideCapture)
    { try EarthUSDZPathLayer.read(metadata: Data(northUp.utf8), layer: layer.bytes) }
    #expect(throws: EarthExportPathCollection.Issue.invalid)
    { try EarthUSDZPathLayer.read(metadata: Data("{}".utf8), layer: layer.bytes) }
    #expect(throws: EarthExportPathCollection.Issue.invalid)
    { try EarthUSDZPathLayer.read(metadata: Data(metadata.utf8), layer: nil) }
}
