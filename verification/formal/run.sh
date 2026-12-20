#!/usr/bin/env bash
# Use the existing system tools only when FORMAL_NATIVE=1 is explicitly set.
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ "${FORMAL_NATIVE:-0}" != 1 ]]; then
    env_dir="${XDG_CACHE_HOME:-$HOME/.cache}/protocol-emulator/formal-0.72-z3-4.13.4"
    if [[ ! -x "$env_dir/bin/python" ]]; then
        python3 -m venv "$env_dir"
    fi
    if [[ ! -x "$env_dir/bin/yowasp-sby" || ! -x "$env_dir/bin/z3" ]]; then
        "$env_dir/bin/python" -m pip install --only-binary=:all: \
            yowasp-yosys==0.72.0.0.post1310 z3-solver==4.13.4.0
    fi
    export PATH="$env_dir/bin:$PATH"
fi
exec python3 verification/formal/run.py "$@"
