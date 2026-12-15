# Adjacent.messearth

This version 1 reference package is derived solely from the original
MessEarthKit orientation fixture, authored for the repository. It contains
no captured imagery or third-party assets. The attribution is
`MessEarthKit reference fixture`. The fixture is distributed under the
[MIT License](../../../LICENSE).

The SDK test `earthAssetRoundTripPreservesPreparedDetail` uses the original
`Tools/IntegrationProbe/Fixtures/Orientation/block.glb`. It adds a center
vertex to the ground, makes that ground double-sided, and applies child scale
(2.5, 10, 1) before the existing parent translation (1, 0.5, -1).
Two placements of this same source at east -5 and +5 meters share WGS84
origin (0°, 0°, 0 m). Each prepared model has one placement.

| Region | Minimum XYZ | Maximum XYZ |
| --- | --- | --- |
| 1, west | (-4, 0.5, -5) | (6, 8.5, -1) |
| 2, east | (6, 0.5, -5) | (16, 8.5, -1) |

Both levels meet at X = 6 along the ground from Z = -5 to -1. Each ground
covers 40 square meters. Each building rises eight meters. The unlit ground
factor is white and the building factor is (0.65, 0.72, 0.8, 1). The ground
uses nearest filtering and clamped UVs. The detail image is red northwest,
green northeast, blue southwest and yellow southeast. The overview is one
RGBA8 sample (128, 128, 64, 255). A 0.5 triangle target and 0.1 m error
limit yield 14 triangles per overview and 16 per detail page.

| Read order | Bytes added | Cumulative bytes |
| --- | ---: | ---: |
| manifest.json | 1,214 | 1,214 |
| overview-1.bin | 1,132 | 2,346 |
| overview-2.bin | 1,132 | 3,478 |
| detail-1.bin | 1,348 | 4,826 |
| detail-2.bin | 1,348 | 6,174 |

The [manifest](Adjacent.messearth/manifest.json) records the source manifest
digest, both prepared input fingerprints and all four payload digests.
The reference manifest SHA-256 is
`cced8af6cf1008d4f02dfae26e40918bcb5e4cc11b450acae9cd2dceee1c4549`.

To produce another sample from the
[original SDK checkout](https://github.com/jvcleave/MessEarthKit/tree/afb3e2d055d5f5c773b747bb61e0d9a4d74fda53),
set
`MESS_EARTH_FIXTURE_DESTINATION` to a new absolute directory path ending in
`.messearth` and run the focused SDK test above. It copies the generated
directory after comparison against the prepared source. Compare the results
before replacing a reference, since input metadata serialization can affect
the fingerprints.
