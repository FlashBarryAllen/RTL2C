#!/usr/bin/env bash
# Build the soc_top SystemC simulation in either Verilator mode.
# Usage: ./verilator_compile.sh [flat|hierarchical]
set -euo pipefail

mode=${1:-flat}
case "$mode" in
    flat)
        mode_args=()
        default_obj_dir="RTL/soc_top_flat_obj_dir"
        ;;
    hierarchical)
        mode_args=(--hierarchical)
        default_obj_dir="RTL/soc_top_hierarchical_obj_dir"
        ;;
    *)
        echo "Usage: $0 [flat|hierarchical]" >&2
        exit 2
        ;;
esac

root_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root_dir"
if [[ $mode == hierarchical ]]; then
    mode_args+=("$root_dir/RTL/top/hierarchical.vlt")
fi

if [[ -n ${VERILATOR:-} ]]; then
    verilator_bin=$VERILATOR
elif [[ -n ${VERILATOR_ROOT:-} && -x ${VERILATOR_ROOT}/bin/verilator ]]; then
    verilator_bin=${VERILATOR_ROOT}/bin/verilator
else
    verilator_bin=$(command -v verilator)
fi
if [[ $verilator_bin != /* ]]; then
    verilator_bin=$(command -v "$verilator_bin")
fi
if [[ ! -x $verilator_bin ]]; then
    echo "Verilator executable not found: $verilator_bin" >&2
    exit 1
fi

obj_dir=${OBJ_DIR:-"$root_dir/$default_obj_dir"}
build_dir=${BUILD_DIR:-"$root_dir/build/systemc-$mode"}
cmake_bin=${CMAKE:-cmake}
jobs=${JOBS:-1}

mkdir -p "$obj_dir"

echo "== Verilator SystemC model: soc_top ($mode) =="
"$verilator_bin" --sc --trace --vpi -Wno-fatal \
    --top-module soc_top \
    "${mode_args[@]}" \
    -f "$root_dir/RTL/top/soc_top.filelist" \
    --Mdir "$obj_dir"

# OBJCACHE= avoids a user-local ccache directory that may be read-only.
make -C "$obj_dir" -f Vsoc_top.mk CXX=g++ OBJCACHE=

echo "== CMake SystemC executable =="
"$cmake_bin" -S "$root_dir" -B "$build_dir" \
    -DVERILATOR_MODE="$mode" \
    -DVERILATOR_EXECUTABLE="$verilator_bin"
"$cmake_bin" --build "$build_dir" --parallel "$jobs"

echo "Done: $build_dir/soc_top_systemc"
