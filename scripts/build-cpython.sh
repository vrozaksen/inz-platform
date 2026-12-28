#!/usr/bin/env bash
# CPU-heavy test workload: compiles CPython and prints how long each phase took.
# Tekton and Forgejo Actions run this same script, so only the CI system differs.
set -euo pipefail

version=3.15.3
sha256=56662f9aa410e0477977b21dcda5f81884e5e0083c915e7259d2f4ccde4fb1a8
jobs=${JOBS:-4}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

phase() {
    local name=$1 start=$EPOCHREALTIME
    shift
    if ! "$@" >"$name.log" 2>&1; then
        tail -n 40 "$name.log"
        echo "$name failed"
        exit 1
    fi
    awk -v n="$name" -v s="$start" -v e="$EPOCHREALTIME" 'BEGIN { printf "%-10s %7.1f s\n", n, e - s }'
}

download() {
    curl -fsSLo python.tar.xz "https://www.python.org/ftp/python/$version/Python-$version.tar.xz"
    echo "$sha256  python.tar.xz" | sha256sum --check
}
unpack() { tar -xf python.tar.xz --strip-components=1; }
smoke_test() { ./python -m test test_json test_re test_dict; }

echo "CPython $version, jobs: $jobs"
phase download download
phase unpack unpack
phase configure ./configure
phase compile make -j "$jobs"
phase test smoke_test
./python --version
