# MessEarthAssetKit contributor guidance

Start with the [README](README.md) and [format reference](docs/FORMAT.md).
Keep the package usable from a standalone checkout.

## Documentation

- Write for people working directly with the library. Keep requirements,
  installation, API usage, compatibility, limitations and verification steps
  here. Document a host only when necessary to explain a supported integration.
- Keep wire-format rules in the format reference. Update it alongside changes
  to the reader or writer. Distinguish file compatibility from Swift API
  compatibility in release notes.
- Keep fixture origins, generation instructions, licenses, attribution and
  expected results beside the fixtures. Document any dependencies needed
  to reproduce the results.
- Keep adoption plans, development diaries, private paths, task handoffs and
  host-specific implementation decisions in the relevant maintainer or host
  workspace. No contributor should need access to those records.
- Link only to files that exist. Document available releases and commands
  accurately. Identify proposed changes as proposals.

## Package boundary

The package owns the catalog, packed ranges, binary pages, writer and preview
metadata. Keep APIs independent of UI frameworks, renderers, network services
and application storage. Callers own authorization and the lifetime of the
bytes they supply. Preserve bounded reads and page-at-a-time operation.

Reject malformed or unsupported input explicitly. Validate lengths and indices
before accessing bytes. Preserve vertex positions, UVs, winding, material
values and credits. Never use placeholder geometry to hide a failure.

## Verification

For documentation-only work, check links, examples against the documented
format and the scoped diff. For code changes, exercise the affected format
versions with local synthetic fixtures. Include independent known bytes as
well as round trips, and test malformed data with valid hashes. Keep generated
build products and captured cities out of the repository.
