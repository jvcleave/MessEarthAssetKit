# MessEarthAssetKit

MessEarthAssetKit reads and writes versions 1 through 4 of the `.messearth`
format in Swift. For a large city, you can show a thumbnail, load the overview
and request higher resolution just for the regions in view.

## Installation

[Version 1.1.0](https://github.com/jvcleave/MessEarthAssetKit/tree/1.1.0)
requires Swift tools 6.2 or later and macOS 15.6 or later. The library uses
Foundation and CryptoKit and has no external package dependencies.

In Xcode, add `https://github.com/jvcleave/MessEarthAssetKit.git` as a
package dependency, select version `1.1.0` and link the `MessEarthAssetKit`
product to your target.

For SwiftPM, add the following entry to the package's `dependencies` array.

```swift
.package(url: "https://github.com/jvcleave/MessEarthAssetKit.git", exact: "1.1.0")
```

Add the product to the consuming target's `dependencies` array.

```swift
.product(name: "MessEarthAssetKit", package: "MessEarthAssetKit")
```

## What a reader needs

A `.messearth` asset is a directory that macOS can present as one file.
Start with `manifest.json`. A region is a bounded part of the asset, and a
page is its geometry and appearance at one level of detail.

| To do this | Read these bytes |
| --- | --- |
| Inspect the asset | Manifest and, when available, `metadata.json` and `thumbnail.png` |
| Show the overview | One overview page per region |
| Refine one region in v1 or v2 | The region's detail file |
| Refine one region in v3 or v4 | The corresponding byte range in a numbered pack |

The library works with bytes supplied by the caller. The host owns file access,
scheduling, caching and rendering. A reader can validate an asset without a
graphics device, an acquisition service or an account with a map provider.

See the [format reference](docs/FORMAT.md) for the three profiles, coordinate
conventions, page layout, size limits and integrity checks. Package release
numbers and asset format versions are independent.

## Read one page at a time

The host supplies the two read operations below. Restrict them to regular
files directly inside the authorized package directory. Reject symlinks,
enforce the size limit while reading and perform I/O and decoding off the
main thread. For a previously approved asset, pass its trusted manifest
digest when reopening it.

The first callback reads a file given its name and maximum byte count.
`readOverview` passes each page to the caller as it becomes available.
Use `readDetail` for an individual v1 or v2 detail file.

```swift
import Foundation
import MessEarthAssetKit

func readOverview(
    expectedManifestSHA256: String?,
    read: (String, Int) throws -> Data,
    accept: (Int, EarthAssetPage) throws -> Void
) throws -> EarthAssetCatalog {
    let manifest = try read(EarthAssetCatalog.manifestName, EarthAssetCatalog.maximumExpandedManifestBytes)
    let catalog = try EarthAssetCatalog(manifestData: manifest, expectedSHA256: expectedManifestSHA256)
    for region in catalog.manifest.regions {
        let file = region.overview
        let data = try read(file.name, file.byteCount)
        let page = try catalog.decode(data, regionID: region.id, level: .overview)
        try accept(region.id, page)
    }
    return catalog
}

func readDetail(
    catalog: EarthAssetCatalog, id: Int,
    read: (String, Int) throws -> Data
) throws -> EarthAssetPage {
    guard catalog.packs.isEmpty else { throw EarthAssetError.unsupportedFormat }
    let file = try catalog.region(id).detail
    let data = try read(file.name, file.byteCount)
    return try catalog.decode(data, regionID: id, level: .detail)
}
```

For v3 and v4, distant, medium and native descriptor names are logical identifiers.
Open the numbered pack selected by the catalog. Check its length against
`pack.byteCount` and read only the indicated range. Here the callback takes
the physical filename and the exact byte range.

```swift
func readCityPage(
    _ catalog: EarthAssetCatalog, id: Int, level: EarthAssetCatalog.Refinement,
    read: (String, Range<Int>) throws -> Data
) throws -> EarthAssetPage {
    let slice = try catalog.slice(id, level: level)
    let bytes = try read(catalog.packs[slice.pack].name, slice.range)
    return try catalog.decode(bytes, regionID: id, refinement: level)
}
```

Check that the new page has the same mesh IDs in draw order as its city
overview. Replace the previous level for that region when the new one is
ready. Each page retains its bytes. Draw ranges are relative to the start of
`page.bytes`. Use `withUnsafeBytes` or add `page.bytes.startIndex` when
indexing a slice. Release the page when finished with its ranges.

## Preview and export

To show a preview, read the manifest and the [optional preview pair](docs/FORMAT.md#optional-preview).
Use `EarthAssetPreview(metadata:thumbnail:catalog:)` to check the metadata
and hashes. The host checks that the thumbnail contains one 512 × 320 PNG
image before decoding. A preview requires no page or pack reads.

To export, create an [EarthAssetPageWriter](Sources/MessEarthAssetKit/EarthAssetPageWriter.swift)
per region and level. Append the draws and call `finish()` to obtain the
page bytes. The writer rejects duplicate mesh IDs, nonfinite vertex data,
invalid colors and out-of-range indices. A failed append leaves prior draws
intact. For city refinements use the detail header and set
`maximumBytes` to `EarthAssetCatalog.maximumCityPageBytes`.
Build the region descriptors, then use [EarthAssetCatalog.encode](Sources/MessEarthAssetKit/EarthAssetCatalog.swift)
to produce the manifest. The host writes the files in the
[specified order](docs/FORMAT.md#city-packs) and publishes the completed package.

Pass `expandedCity: true` to write a v4 city. Use `coversEntireSource: false`
for an independent part of a larger capture. The default writer still
emits v3 for a complete city. Readers from release 1.0.0 reject v4.

## Build and verify

From the checkout root on Apple silicon, run these commands with an external
scratch directory.

```sh
scratch="$HOME/Library/Developer/Xcode/DerivedData/MessEarthAssetKit/standalone/swiftpm"
swift build --arch arm64 --scratch-path "$scratch"
swift test --arch arm64 --scratch-path "$scratch"
```

The [Adjacent fixture](Tests/MessEarthAssetKitTests/Fixtures/README.md)
requires 3,478 bytes for the manifest and both overviews. Reading the west
detail raises the total to 4,826 bytes. Reading the east detail brings it to
6,174 bytes. The tests check these reads, reproduce every reference page
byte for byte, and exercise invalid draws, neighborhood bounds, pack
boundaries, preview integrity and malformed data with recomputed hashes.
All test inputs are local.

## Compatibility

Existing v1, v2 and v3 assets need no conversion. When moving from an
embedded copy, replace the local target with the package product in the
same change. Keep `import MessEarthAssetKit` and remove the duplicate
target. The standalone writer checks each draw before accepting it.
A caller that previously wrote an invalid draw now receives
`EarthAssetError.invalidPage` from `append`.

## License

The library, documentation and synthetic test fixture are available under
the [MIT License](LICENSE). An exported asset retains its own attribution
and usage terms.

## Origin and contributions

The library, tests and synthetic fixture originated in
[MessEarthKit at afb3e2d](https://github.com/jvcleave/MessEarthKit/tree/afb3e2d055d5f5c773b747bb61e0d9a4d74fda53/Packages/MessEarthAssetKit).
See the [contributor guidance](AGENTS.md) for documentation, verification and
fixture requirements.
