#!/usr/bin/env bash
# Include the exact Rust toolchain, the data embedded in the client, and the platform's build inputs.
# Git tree IDs cover tracked files only, including in a sparse checkout.
set -euo pipefail
{
  rustc -Vv
  git ls-tree HEAD -- .github/client-key.sh engine/rust engine/proto shared/search-*.json data/stations3d "$@"
} | git hash-object --stdin
