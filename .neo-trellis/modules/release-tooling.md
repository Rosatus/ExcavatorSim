# Release tooling

## Scope and entry points

Observed implementation: `tools/build_release_dist.ps1` builds complete Windows
and Linux game packages; `tools/build_gateway_dist.ps1` updates Gateway packages
only. `tools/godot_voxel_toolchain.py` and its PowerShell wrapper validate pinned
engine/template artifacts and prepare isolated export projects.
`tools/build_manifest.py` records source identity and shipped file hashes;
`tools/package_linux_release.sh` creates the archive with executable permissions.
The release procedure and validation limits are in
[`docs/release-candidate.md`](../../docs/release-candidate.md).

## Installation boundary

Confirmed release contract: a failed build must not overwrite the existing
platform release. Full-release Gateway builds receive explicit output paths
under `.release-staging-*`; game exports, checks, manifests and archive creation
finish there before `Install-StagedRelease` replaces Windows, Linux and the Linux
archive. Its backups restore the old package on installation failure.

Observed correction (2026-11-11): the former Linux Gateway builder used its
default output inside the published `godot/dist/linux` before staging installation.
A later game export failure could leave old game/new Gateway files and invalidate
the old manifest. Both Gateway targets now build under full-release staging.
After successful installation, recordings in old package `can_gateway/output`
are moved from backups to `output/release-build-residue`; failed builds or installs
retain recordings in the original/restored packages.

Gateway-only updates deliberately target `dist/can_gateway` and
`godot/dist/linux/can_gateway`. They do not rebuild the game or Linux archive;
do not confuse this narrower command with a complete release.

## Focused verification

`tools/tests/test_build_release_dist.py` executes real PowerShell orchestration
against temporary directory trees with native builders stubbed. It verifies
export failure, installation rollback and successful artifact/residue placement.
This establishes staging behavior, not successful native builds or exports.
Toolchain and Gateway-only tests live alongside it. Use the client
[validation budget](godot-client/validation-budget.md) to select any additional
packaged runtime gate; do not overwrite existing packages merely to run a test.
