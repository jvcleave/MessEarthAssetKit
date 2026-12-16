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
