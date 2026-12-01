#!/usr/bin/env bash
# Fills runtime/out/arm64-v8a and runtime/out-tawcroot from an official DSH Go
# arm64 APK. runtime/build-runtime.sh needs an x86_64 Linux host; on macOS this
# reuses the files that host already produced for the same release, and
# check_runtime_bundle.py verifies every one of them against the APK's own
# manifest.json.
#
#   bash tooling/import-runtime-from-apk.sh ~/dev/dsh-go-1.5.0-arm64.apk
set -euo pipefail

ROOT=$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
apk=${1:?usage: import-runtime-from-apk.sh path/to/dsh-go-arm64.apk}
[[ -f $apk ]] || { echo "no APK at $apk" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/dsh-runtime.XXXXXX")
trap 'rm -rf "$work"' EXIT

# Only the entries this build needs.
unzip -q -o "$apk" 'assets/runtime/*' 'lib/arm64-v8a/libproot.so' 'lib/arm64-v8a/libproot-loader.so' \
  'lib/arm64-v8a/libtalloc.so' 'lib/arm64-v8a/libandroid-shmem.so' 'lib/arm64-v8a/libtawcroot.so' -d "$work" \
  2>/dev/null || unzip -q -o "$apk" -d "$work"

assets="$ROOT/runtime/out/arm64-v8a/assets/runtime"
jni="$ROOT/runtime/out/arm64-v8a/jniLibs/arm64-v8a"
tawc="$ROOT/runtime/out-tawcroot/jniLibs/arm64-v8a"
mkdir -p "$assets" "$jni" "$tawc"

cp -R "$work/assets/runtime/." "$assets/"
for so in libproot.so libproot-loader.so libtalloc.so libandroid-shmem.so; do
  cp "$work/lib/arm64-v8a/$so" "$jni/$so"
done
[[ -f $work/lib/arm64-v8a/libtawcroot.so ]] && cp "$work/lib/arm64-v8a/libtawcroot.so" "$tawc/libtawcroot.so"

chmod +x "$jni"/*.so
echo "assets: $(ls "$assets" | tr '\n' ' ')"
echo "jniLibs: $(ls "$jni" | tr '\n' ' ')"
[[ -f $tawc/libtawcroot.so ]] && echo "tawcroot: $(ls -lh "$tawc/libtawcroot.so" | awk '{print $5}')"
python3 -I "$ROOT/tooling/check_runtime_bundle.py" arm64
