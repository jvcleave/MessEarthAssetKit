# The .messearth file format

This reference describes the v1 through v4 delivery formats.
The [package overview](../README.md) describes the scope of the Swift library.

## Opening an asset

Treat the selected package directory as the root. Accept regular files directly
inside it, reject symbolic links and validate lengths before allocating buffers.
Read bounded UTF-8 JSON from `manifest.json`. Versions 1–3 allow 4 MiB.
The v4 reader accepts up to 64 MiB. A package digest is the
lowercase SHA-256 of the exact manifest bytes. Reformatting the JSON changes it.
If a caller supplies a trusted digest, compare it before using the catalog.
A matching hash establishes integrity only relative to that digest.

Read `version` and `profile` together. Reject unknown combinations.

| Version | Profile | Storage |
| --- | --- | --- |
| 1 | `opaque-unlit-rgba8` | Individual overview and detail files |
| 2 | `opaque-unlit-neighborhood-rgba8` | Two files per region, with one paired region from two captures |
| 3 | `opaque-unlit-city-rgba8` | Individual overview files and three packed refinements per region |
| 4 | `opaque-unlit-city-rgba8` | Expanded or partial city with the same four levels |

The root carries `sourceSHA256`, `coversEntireSource`, `origin`, `attributions`,
`overviewTriangleFraction`, `maximumErrorMeters`, `overviewTextureDimension`
and `regions`. Retain the attribution strings. The source digest identifies the
capture. It differs in purpose from the digest of the exported manifest.

The origin is WGS84 latitude and longitude in degrees followed by ellipsoid
height in meters. Positions use local meters with east along +X, up along +Y
and north along −Z. Subtract the geographic origin before narrowing positions
to Float32. Bounds contain `minimum` and `maximum` XYZ triples.

A manifest has at least one region. Versions 1–3 allow up to 4,096.
Each region has a unique positive UInt32 `id`,
`parentID` zero, `bounds`, `sourceSHA256`, `overviewErrorMeters`, `overview`
and `detail`. IDs may have gaps. Each page descriptor supplies a fixed `name`,
positive `byteCount` and lowercase `sha256`. Verify both the length and digest
of the selected bytes, then validate page structure and bounds. Never derive
a file path from an unchecked descriptor. The Swift schema is defined by
[EarthAssetCatalog.Manifest](../Sources/MessEarthAssetKit/EarthAssetCatalog.swift).

## Optional path resource

A complete standard v3 or v4 city may include a `paths` descriptor in the
manifest. Omit the key when absent. The only fields are `name` (exactly
`paths.json`), `byteCount` (1 through 8 MiB) and `sha256` (the lowercase
SHA-256 of the exact file bytes). Partial cities, v1, v2 and Compact v1
cannot declare this resource. Keep the file beside the manifest. Copy it
with the asset and bind any preview to the final manifest digest.

The host supplies validated UTF-8 geometry JSON. Its `formatVersion` is 1,
`assetReference` matches `sourceSHA256`, and the `geographicOrigin` object
gives the three manifest origin values as `latitude`, `longitude` and
`ellipsoidHeight`. The collection also contains `pathToAsset` (16 column-major
identity values) and a nonempty `paths` array. Each route has a unique UUID
`id`, a unique trimmed `name` and positive-length `positions` in the asset
frame. Each position is a finite XYZ triple in meters. The collection has
at most 100,000 positions.

Use `catalog.manifestAddingPaths(bytes)` on an unpublished city. The result
is the updated manifest. On reopen, `catalog.readPaths` requests the exact
name and byte limit only when declared. Use `catalog.readPathResource` to receive
both the exact bytes and the validated `EarthExportPathCollection`. Both
APIs check descriptor integrity, version, source, origin, identity transform
and every route. Names are unique after lowercasing and contain at most
512 UTF-8 bytes. Reject control characters, unknown fields, non-UTF-8 JSON
and invalid routes. The city has no request rectangle. Check geographic
coverage at export. Preserve the original bytes and manifest when copying.

### Original mesh USDZ

`EarthUSDZPathLayer.read(metadata:layer:)` checks the optional descriptor
in decoded root export metadata (up to 1 MiB) and requires an exact match
between the declaration and the supplied member. The caller must establish
unique archive membership and apply `EarthUSDZPathLayer.maximumBytes` before
extraction. Size and digest cover all of `paths.usda`, an inert UTF-8 layer
containing the collection in canonical Base64 in `messEarthPaths`. The
reader checks the original mesh profile, source, origin and rotated request
rectangle. The caller owns archive, mesh and stage validation.

## Overview and detail

For v1 and v2, use `overview-<id>.bin` and `detail-<id>.bin` with decimal IDs.
An ordinary region's bounds contain its overview and equal the extrema of its
detail geometry. The overview texture side limit is 1 to 1,024 pixels.
A full-resolution detail texture can be up to 16,384 pixels per side.

An optional `optimizedOverview` record identifies a complete, approximate
copy. Both levels may contain reduced geometry. The record gives a positive
`sourceTriangleCount` and a `detailTextureDimension` between the overview
texture limit and 1,024 pixels. For ordinary regions the reference exporter
uses the same reduced geometry at both levels and resizes each image from
the original. Detail can therefore be approximate.

`overviewTriangleFraction` is a target greater than zero and at most one.
Each region's `overviewErrorMeters` is the simplifier's absolute error,
between zero and `maximumErrorMeters` inclusive. It excludes texture changes.
The reference exporter locks mesh borders. When shrinking a texture, it
scales the long side to the limit and rounds the short side to the nearest
pixel, with a minimum of one. Each output texel averages a non-overlapping
integer box of encoded RGBA8 samples, rounding ties up.

In v2 the complete optimized base has one region selected by
`neighborhood.regionID`. Its overview represents the base capture and its
detail represents a finer capture. Validate each page against its own
`overviewBounds` or `detailBounds`. The region bounds are their union.
The two surfaces need not coincide. Use one level per pixel for this region.
The paired overview uses the base detail texture limit. The paired detail
can use the full 16,384-pixel limit. The unique `detailSourceSHA256` must
match the selected region's source and differ from the base source digest.
The positive `detailRequestMeters` is smaller than `overviewRequestMeters`.
These settings describe acquisition resolution.

## City packs

A v3 city covers one complete source. A v4 city can cover the entire
source or a spatial subset. A subset must set `coversEntireSource` to
false. Keep the source digest, origin, region IDs and credits intact
across parts. Load each part independently in the shared coordinate
frame. Versions 3 and 4 have neither `neighborhood` nor
`optimizedOverview`. All four levels for a region must have identical bounds
and matching mesh IDs in draw order. Check that correspondence when pairing
a refinement with its overview.

| Level | Descriptor | Physical location | Maximum texture side |
| --- | --- | --- | ---: |
| Overview | `overview` | `overview-<id>.bin` | 64 px |
| Distant | `intermediate.distant` | Pack range | 128 px |
| Medium | `intermediate.medium` | Pack range | 256 px |
| Native | `detail` | Pack range | 16,384 px |

The refinement descriptors use logical names `distant-<id>.bin`,
`medium-<id>.bin` and `detail-<id>.bin`. To locate the physical bytes, walk
regions in manifest order. Within each region process Distant, Medium and
Native in that order. Begin at byte zero of `levels-0.bin`. If adding the
next page would exceed 64 MiB, start the next numbered pack at offset zero.
A page fits wholly in one pack. There is no padding. Validate pack lengths
against the derived ranges.

For example, with 60 MiB already allocated, a 4 MiB page ends exactly at the
first pack's limit. The following page starts at byte zero of `levels-1.bin`.
A reader can request that single range without loading either complete pack.

| Limit | v1 and v2 | v3 | v4 |
| --- | ---: | ---: | ---: |
| Combined overview bytes | 64 MiB | 320 MiB | No separate cap |
| Individual page | 128 MiB | 8 MiB | 64 MiB |
| Draws per page | 65,536 | 65,536 | 65,536 |
| Number of packs | None | 96 | No separate cap |

In v4 the manifest budget and UInt32 IDs bound the index. Prefer 8 MiB
pages and allow a larger indivisible mesh up to a whole pack. A reader
should budget memory and open files independently of package size.

## Packed page layout

All words are little-endian and four-byte aligned. The 16-byte header contains
four UInt32 values in order — the magic `EAR1` (`0x31524145`), region ID,
level and positive draw count. Level 0 means overview. Level 1 means detail
and is also used by every packed refinement. The descriptor distinguishes
those refinements. Draw records follow consecutively without padding.

| Offset from draw start | Type | Value |
| --- | --- | --- |
| 0 | UInt32 | Unique mesh ID within the page |
| 4, 8 | UInt32 each | Vertex count and index count |
| 12, 16 | UInt32 each | Texture width and height, both zero for a solid surface |
| 20 | UInt32 | Sampler and sidedness flags |
| 24 | Four Float32 | Linear RGBA base factor |
| 40 | Nine Float32 per vertex | XYZ, UV and linear RGBA, 36 bytes per vertex |
| After vertices | UInt32 per index | Draw-local triangle list in source winding |
| After indices | Four bytes per texel | Tightly packed straight RGBA8 in top-left row order |

Bits 0–1 and 2–3 encode U and V wrap respectively. Values 0, 1 and 2 mean
clamp, repeat and mirrored repeat. Bits 4–5 encode mip filtering with 0 for
none, 1 for nearest and 2 for linear. Bits 6 and 7 select nearest magnification
and minification when set, linear otherwise. Bit 8 enables double-sided drawing.
Reject reserved bits and values. Solid draws clear bits 0–7.

Require finite vertex values, color components in [0, 1], at least three
vertices and a positive multiple of three indices. Every index must be
smaller than its draw's vertex count. Reject truncated or trailing bytes.
Sample RGB as sRGB and multiply the linear result by the base factor and
interpolated vertex color. UV (0, 0) is the top-left corner. The original
appearance is opaque and unlit. Ignore alpha for opaque drawing. Pages carry
no normals or mip chains. Generate mip levels when the sampler requests them.

## Optional preview

The preview consists of `metadata.json` and `thumbnail.png`. Accept the
absence of both. Reject an incomplete pair or mismatched metadata. A preview
requires only these two files and the manifest.

- Limit metadata to 16 KiB. Version 1 records `version`, `name`, `profile`,
  `origin`, `bounds`, `regionCount`, `pageBytes`, `manifestSHA256` and
  `thumbnailSHA256`. The name is the export stem at publication
  and must occupy 1 to 1,024 UTF-8 bytes.
- Check the profile, origin, union bounds, region count and total page bytes
  against the catalog. Count all levels once, excluding the manifest and
  preview files.
- Limit the PNG to 1 MiB. Check both hashes and require a single 512 × 320
  image before decoding. No preview field selects a geometry file or pack.

## MESS Earth Compact v1

Compact is a separate directory format with the extension
`.messearthcompact` and the eight-byte ASCII identifier `MESSCOMP`.
Version 1.2.0 adds it as an experimental format. The Swift package release, Compact
version and embedded city version are independent.

The package contains `compact.bin`, one or more `compact-<n>.bin` packs
and, if declared, `thumbnail.png`. Derive filenames exactly as specified.
The directory and its files must not be symbolic links. Reject mismatches
between the extension, identifier, version and any managed record. Never
retry an invalid package as a different format. A managed record also
pins the lowercase SHA-256 of the **entire** `compact.bin`, including its
trailer. Without a trusted external digest, checks establish internal
consistency only.

### Compact manifest

All integers in `compact.bin` are unsigned little-endian 32-bit words.
Each digest outside JSON is 32 raw SHA-256 bytes. No alignment padding is
present, including after JSON sections.

| Offset | Content |
| ---: | --- |
| 0 | Eight bytes `MESSCOMP` |
| 8 | Version 1 |
| 12 | Region count R, from 1 through 65,536 |
| 16 | City JSON byte count C, positive and at most 64 MiB |
| 20 | Preview JSON byte count P, zero through 16 KiB |
| 24 | C original bytes of a validated v3 or v4 manifest |
| 24 + C | P original bytes of preview metadata |
| 24 + C + P | R region records of 272 bytes each in city manifest order |
| 24 + C + P + 272R | SHA-256 of every preceding byte, then end of file |

The exact size is 56 + C + P + 272R bytes, at most 84,951,096 bytes.
Check limits before multiplication or allocation. Use 64-bit arithmetic.
The embedded region count must equal R. Apply the existing city's version,
profile, [bounds, coordinate system and attribution](#opening-an-asset),
[coverage and level limits](#city-packs) without modification. Its file
descriptors supply the decoded lengths and digests. They are logical
identifiers only. No original overview files or level packs are required.

For P greater than zero, supply the exact thumbnail bytes (at most 1 MiB).
Check the [preview](#optional-preview) against the embedded city manifest
and decoded page counts. For P equal to zero the thumbnail must be absent.
The thumbnail hash is bound by the embedded preview metadata.

### Region and page records

A region starts with the SHA-256 of the ordered mesh IDs in its Overview,
each encoded as one little-endian UInt32 with no count or padding. All
four levels must reproduce this digest. This permits a Native request to
validate draw order before any Overview request. Four 60-byte records
follow, in Overview, Distant, Medium, Native order.

| Byte offset within page record | Content |
| ---: | --- |
| 0 | Region ID, equal to the containing city region ID |
| 4 | Level 0, 1, 2 or 3 in the order above |
| 8 | Zero-based pack number |
| 12 | Byte offset into that pack |
| 16 | Stored length in bytes |
| 20 | Decoded length, equal to the embedded descriptor's byte count |
| 24 | Codec 0 for verbatim or 1 for LZFSE |
| 28 | SHA-256 of exactly the stored range |

Each stored length is positive and at most 64 MiB. Decoded EAR1 lengths
are multiples of four, at least 176 bytes and at most 8 MiB for v3 or
64 MiB for v4. The maximum number of pages and packs is 262,144 each.
Begin at offset zero of `compact-0.bin`. Append each whole stored page
in record order. When the remaining space in the 64 MiB pack is smaller
than the next stored length, start the next numbered pack at offset zero.
Otherwise continue at the previous end. A pack ends with its last page.
Recompute placements and compare with the index. Reject gaps, overlaps,
unnecessary rollovers, out-of-order records and physical length differences.
Only the selected pack needs to be opened for a single read.

### Page validation

1. Require the selected regular file's exact pack size, the exact range
   length and its stored digest before allocating decoder output.
2. Verbatim pages have equal stored and decoded lengths. An LZFSE page
   must be strictly smaller than the decoded length and contain one
   complete independent stream. Compact v1 accepts the
   [LZFSE block types](https://github.com/lzfse/lzfse/blob/master/src/lzfse_internal.h)
   `bvx-`, `bvxn` and `bvx2`. Require positive block output sizes summing
   to the decoded length and one `bvx$` marker exactly at the end. Reject
   other block types, incomplete blocks and trailing or concatenated data.
3. Bound scratch to 64 KiB per decoder and 1 MiB per encoder. Reject a
   larger platform scratch requirement. Decode into the declared length
   plus one guard byte. Require the returned length to equal the declared
   length. Keep stored bytes, output, scratch and decoded draw metadata
   in the caller's working-set budget.
4. Check the original descriptor SHA-256 and validate the reconstructed
   [EAR1 page](#packed-page-layout) including region, level, geometry,
   sampler, texture dimensions, exact bounds and mesh order. Distant,
   Medium and Native all have EAR1 level 1. Reject failures without
   substituting a different level or codec.

The automatic writer attempts LZFSE within a buffer one byte smaller
than the validated page. If no complete stream fits, it emits the original
page with codec 0. A writer may explicitly choose verbatim storage.
Compression output can differ between encoders. Decoded bytes must match
exactly. There is no lossy conversion, cross-page dictionary or GPU format
change.
