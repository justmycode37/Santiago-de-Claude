# Shaders

Precompiled Metal shader libraries (`.metallib`) for the 3D map (`apps/ios/Santiago/World/`), so the first launch after an
install or update does not spend seconds compiling MSL text.

Each library is stored under `apps/ios/Santiago/Resources/Shaders/<platform>/<sha256>.<platform>.metallib`, keyed by the
SHA-256 of the exact MSL text (`WorldShaders.common + source`), compile options (`mathMode = .fast`,
`mathFloatingPointFunctions = .fast`), language version (`metal3.2`), and minimum iOS deployment target (`26.0`). Only
the variant for the built platform (`iphoneos` or `iphonesimulator`) goes into the app. When a hash is missing (for
example on a branch that edited a shader), `WorldGPU.library` falls back to compiling the text at runtime, so a stale
pack can only be slower, never wrong.

## Commands

```bash
# Check which libraries are missing, corrupt, or stale in the pack (needs no Metal toolchain):
apps/ios/scripts/shaders/check.sh

# Rebuild the pack on one of GitHub's Intel Macs, which are sooner to be had than the others (commits the updated pack to the dispatched branch, never main, and uploads an artifact):
gh workflow run iOS --ref native-ios-dev -f only=shaders

# Commits pushed by GITHUB_TOKEN do not trigger CI checks automatically; run checks explicitly if needed:
gh workflow run iOS --ref native-ios-dev

# Or download the artifact into a local branch manually:
rm -rf apps/ios/Santiago/Resources/Shaders && gh run download <run-id> -n shaders -D apps/ios/Santiago/Resources/Shaders

# Or locally on a Mac that has the Xcode Metal toolchain installed:
apps/ios/scripts/shaders/build.sh
```

Run `apps/ios/scripts/shaders/check.sh` (also enforced by `apps/ios/scripts/dev.sh archive`) before each TestFlight build and
rebuild the pack if any shader changed.
