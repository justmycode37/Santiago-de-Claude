#!/bin/bash
# The Python the vehicle tools run in, once for all working copies: ~/Library/Caches/santiago-vehicles/venv. Prints its path.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; shared="$HOME/Library/Caches/santiago-vehicles"
mkdir -p "$shared"
[ -x "$shared/venv/bin/python" ] || python3 -m venv "$shared/venv"
"$shared/venv/bin/python" -c 'import numpy, skia, astc_encoder, PIL' 2> /dev/null || "$shared/venv/bin/pip" install -q -r "$here/requirements.txt"
echo "$shared/venv/bin/python"
