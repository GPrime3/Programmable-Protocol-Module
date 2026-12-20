#!/usr/bin/env bash
# Optional WSL/Linux setup and run. The regular make regression never needs this.
set -euo pipefail
cd "$(dirname "$0")/../.."

env_dir="${XDG_CACHE_HOME:-$HOME/.cache}/protocol-emulator/vlt-5.54.0-uvmls-0.1.1"
if ! python3 -c 'import sys; sys.exit(sys.version_info < (3, 11))'; then
    echo "This optional launcher needs Python 3.11 or later with venv." >&2
    exit 2
fi
if [[ ! -x "$env_dir/bin/python" || ! -x "$env_dir/bin/pip" ]]; then
    python3 -m venv "$env_dir"
fi

packages=$("$env_dir/bin/python" -c 'import sysconfig; print(sysconfig.get_path("purelib"))')
export VERILATOR_ROOT="$packages/verilator"
export UVM_SRC="$packages/uvmls/third_party/uvm-1.2/src"
if [[ ! -x "$VERILATOR_ROOT/bin/verilator" || ! -f "$UVM_SRC/uvm_pkg.sv" ]]; then
    # Use just the native simulator and bundled SV sources from these wheels.
    "$env_dir/bin/python" -m pip install --only-binary=:all: --no-deps \
        verilator==5.54.0 uvmls==0.1.1
fi

export PATH="$VERILATOR_ROOT/bin:$PATH"
export CXXFLAGS="${CXXFLAGS:-} -std=c++20"
target="${1:-uvm-add}"
case "$target" in
    uvm-add|uvm-alu) ;;
    *) echo "Choose uvm-add or uvm-alu" >&2; exit 2 ;;
esac
exec make -f verification/rtl.mk "$target" UVM_VERILATOR="$VERILATOR_ROOT/bin/verilator"
