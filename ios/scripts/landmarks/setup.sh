#!/bin/bash
# The Python the landmark tools run in, once for all working copies: ~/Library/Caches/santiago-landmarks/venv.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; shared="$HOME/Library/Caches/santiago-landmarks"
mkdir -p "$shared"
[ -x "$shared/venv/bin/python" ] || uv venv -q -p 3.12 "$shared/venv" 2>/dev/null || python3 -m venv "$shared/venv"
if command -v uv > /dev/null; then VIRTUAL_ENV="$shared/venv" uv pip install -q -r "$here/requirements.txt"
else "$shared/venv/bin/pip" install -q -r "$here/requirements.txt"; fi
echo "$shared/venv/bin/python"
