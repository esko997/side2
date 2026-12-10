#!/usr/bin/env bash
set -euo pipefail

# Build a portable x86_64 AppImage for SIDE2 inside a Fedora 41 Podman container
# (glibc 2.40, GCC 14) so the result runs across Bazzite, Fedora, Arch/CachyOS,
# Debian 13, Ubuntu 25+, and SteamOS without host SDL3/LuaJIT/shaderc packages.
#
# Usage:
#   tools/build-appimage.sh                 # builds/reuses cached Containerfile image + incremental build dir
#   tools/build-appimage.sh --clean         # wipes build-appimage/ before building
#   tools/build-appimage.sh --rebuild-image # forces podman rebuild of the cached Fedora 41 builder image
#   tools/build-appimage.sh --in-container  # internal entry point inside container

ROOT=$(cd -- "$(dirname -- "$0")/.." && pwd)
IMAGE="${SIDE2_APPIMAGE_IMAGE:-localhost/side2-appimage-builder:fc41}"
RUNTIME_URL="https://github.com/AppImage/type2-runtime/releases/download/continuous/runtime-x86_64"
RUNTIME_SHA256="617aa77314d57c8b8e4fae9c3f0b35af7b30d5529cb69e98f64f92510ed98a46"

CLEAN_BUILD=0
REBUILD_IMAGE=0
IN_CONTAINER=0
for arg in "$@"; do
  case "$arg" in
    --in-container) IN_CONTAINER=1 ;;
    --clean) CLEAN_BUILD=1 ;;
    --rebuild-image) REBUILD_IMAGE=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

if [[ "$IN_CONTAINER" -eq 0 ]]; then
  mkdir -p "$ROOT/.tools/downloads" "$ROOT/dist"
  if [[ ! -f "$ROOT/.tools/downloads/runtime-x86_64" ]]; then
    curl -qfLsS --retry 2 "$RUNTIME_URL" -o "$ROOT/.tools/downloads/runtime-x86_64.part"
    mv -- "$ROOT/.tools/downloads/runtime-x86_64.part" "$ROOT/.tools/downloads/runtime-x86_64"
  fi
  echo "$RUNTIME_SHA256  $ROOT/.tools/downloads/runtime-x86_64" | sha256sum --check --status \
    || { echo "runtime-x86_64 checksum mismatch (upstream continuous runtime may have updated)" >&2; exit 1; }

  if [[ "$REBUILD_IMAGE" -eq 1 ]] || ! podman image exists "$IMAGE"; then
    echo "=== Building cached AppImage builder image ($IMAGE) ==="
    podman build -t "$IMAGE" -f "$ROOT/packaging/appimage/Containerfile" "$ROOT/packaging/appimage"
  fi

  INNER_ARGS=(--in-container)
  [[ "$CLEAN_BUILD" -eq 1 ]] && INNER_ARGS+=(--clean)

  exec podman run --rm \
    --memory=8g --memory-swap=8g --cpus=4 \
    -v "$ROOT:/work:Z" \
    -w /work \
    -e "SIDE2_GIT_SHA=$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo dev)" \
    "$IMAGE" \
    /bin/bash /work/tools/build-appimage.sh "${INNER_ARGS[@]}"
fi

if ! command -v clang >/dev/null 2>&1; then
  echo "ERROR: builder image is missing clang; rerun with --rebuild-image" >&2
  exit 1
fi

TOOLS="$ROOT/.tools"
mkdir -p "$TOOLS"/{downloads,bin,tmp,zig-cache,cache}

fetch() {
  local name=$1 url=$2 digest=$3
  local file="$TOOLS/downloads/$name"
  if [[ ! -f "$file" ]]; then
    curl -qfLsS --retry 2 "$url" -o "$file.part"
    mv -- "$file.part" "$file"
  fi
  echo "$digest  $file" | sha256sum --check --status || { echo "Checksum mismatch: $file" >&2; return 1; }
}

export PATH="$TOOLS/bin:$TOOLS/cmake-3.31.6-linux-x86_64/bin:$TOOLS/zig-x86_64-linux-0.17.0:$PATH"
if [[ ! -x "$TOOLS/cmake-3.31.6-linux-x86_64/bin/cmake" ]]; then
  fetch cmake.tar.gz https://github.com/Kitware/CMake/releases/download/v3.31.6/cmake-3.31.6-linux-x86_64.tar.gz 5a1133ff103c71eb5120e2cc3de922733e7d8a26a98ae716397e8676adb367bf
  tar -xzf "$TOOLS/downloads/cmake.tar.gz" -C "$TOOLS"
fi
if [[ ! -x "$TOOLS/bin/ninja" ]]; then
  fetch ninja.zip https://github.com/ninja-build/ninja/releases/download/v1.12.1/ninja-linux.zip 6f98805688d19672bd699fbbfa2c2cf0fc054ac3df1f0e6a47664d963d530255
  unzip -o "$TOOLS/downloads/ninja.zip" -d "$TOOLS/bin"
fi
if [[ ! -x "$TOOLS/zig-x86_64-linux-0.17.0/zig" ]]; then
  fetch zig.tar.xz https://ziglang.org/download/0.17.0/zig-x86_64-linux-0.17.0.tar.xz 1cbe9df9f27e6b78d14ccbca43b6703a404ef79ef1c463de901d7f088d4e2026
  tar -xJf "$TOOLS/downloads/zig.tar.xz" -C "$TOOLS"
fi

BUILD="$ROOT/build-appimage"
APPDIR="$BUILD/AppDir"
if [[ "$CLEAN_BUILD" -eq 1 ]]; then
  rm -rf "$BUILD"
fi
rm -rf "$APPDIR"

export ZIG_GLOBAL_CACHE_DIR="$TOOLS/zig-cache"
export TMPDIR="$TOOLS/tmp"
export XDG_CACHE_HOME="$TOOLS/cache"

echo "=== Configuring & building SIDE2 (Release, clang, Ninja) ==="
cmake -S "$ROOT" -B "$BUILD" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
  -DCMAKE_BUILD_RPATH='$ORIGIN/../lib' \
  -DCMAKE_EXE_LINKER_FLAGS="-Wl,--disable-new-dtags" \
  -DSIDE2_BUILD_CLIENT=ON \
  -DBUILD_TESTING=ON
cmake --build "$BUILD" --parallel 4

echo "=== Running headless CTest inside Fedora 41 container ==="
ctest --test-dir "$BUILD" --output-on-failure -E '^(multi_window|pane_modules|shader_effects|terminal_overlays|modal_editor|syntax_render|fuzzy_picker|inline_diff|lsp_ui|mcp_ui)$'

echo "=== Assembling AppDir ==="
mkdir -p "$APPDIR/usr/bin" "$APPDIR/usr/lib" "$APPDIR/usr/share/side2"
cp -a "$BUILD/side2" "$BUILD/side2d" "$BUILD/side2ctl" "$APPDIR/usr/bin/"
cp -a "$ROOT/lua" "$APPDIR/usr/bin/lua"
cp -a "$ROOT/shaders" "$APPDIR/usr/bin/shaders"
cp -a "$ROOT/packaging/appimage/AppRun" "$APPDIR/AppRun"
cp -a "$ROOT/packaging/appimage/side2.desktop" "$APPDIR/side2.desktop"
cp -a "$ROOT/packaging/appimage/side2.svg" "$APPDIR/side2.svg"
ln -sf side2.svg "$APPDIR/.DirIcon"
chmod +x "$APPDIR/AppRun" "$APPDIR/usr/bin/side2" "$APPDIR/usr/bin/side2d" "$APPDIR/usr/bin/side2ctl"

# Build ID used by AppRun to stage side2d cleanly outside the FUSE mount.
DAEMON_HASH=$(sha256sum "$APPDIR/usr/bin/side2d" | cut -c1-12)
printf '%s-%s\n' "${SIDE2_GIT_SHA:-dev}" "$DAEMON_HASH" > "$APPDIR/usr/share/side2/build-id"

# Bundle transitive non-system shared libraries.
# Explicitly exclude host glibc, C++ runtime (so host Mesa/Vulkan ICD dlopen works on newer distros),
# GPU/display/Wayland/X11, and host fontconfig/dbus/systemd libraries.
is_excluded() {
  case "$1" in
    linux-vdso.so*|ld-linux*.so*) return 0 ;;
    libc.so*|libm.so*|libdl.so*|libpthread.so*|librt.so*|libresolv.so*|libutil.so*) return 0 ;;
    libstdc++.so*|libgcc_s.so*) return 0 ;;
    libvulkan.so*|libGL*.so*|libEGL*.so*|libdrm*.so*|libgbm*.so*) return 0 ;;
    libwayland-*.so*|libX11*.so*|libxcb*.so*|libxkbcommon*.so*|libXext*.so*|libXcursor*.so*|libXi*.so*|libXrandr*.so*|libXfixes*.so*|libXss*.so*) return 0 ;;
    libfontconfig.so*|libexpat.so*|libuuid.so*|libz.so*|libglib-2.0.so*|libpcre2-8.so*|libxml2.so*) return 0 ;;
    libdbus-1.so*|libsystemd.so*|libcap.so*|libudev.so*|libasound.so*|libpulse*.so*|libpipewire*.so*|libmount.so*|libblkid.so*|libselinux.so*) return 0 ;;
    *) return 1 ;;
  esac
}

bundle_deps() {
  local target=$1
  while read -r soname arrow path _; do
    [[ "$arrow" == "=>" && -n "$path" && -f "$path" ]] || continue
    if is_excluded "$soname"; then
      continue
    fi
    if [[ ! -f "$APPDIR/usr/lib/$soname" ]]; then
      cp -L "$path" "$APPDIR/usr/lib/$soname"
      chmod 0755 "$APPDIR/usr/lib/$soname"
      bundle_deps "$APPDIR/usr/lib/$soname"
    fi
  done < <(ldd "$target" 2>/dev/null || true)
}

bundle_deps "$APPDIR/usr/bin/side2"
bundle_deps "$APPDIR/usr/bin/side2d"
bundle_deps "$APPDIR/usr/bin/side2ctl"

echo "=== Verifying linked RPATH and ldd resolution on all binaries ==="
for exe in "$APPDIR/usr/bin/side2" "$APPDIR/usr/bin/side2d" "$APPDIR/usr/bin/side2ctl"; do
  echo "--- $exe ---"
  readelf -d "$exe" | grep -E 'RPATH|RUNPATH'
  readelf -d "$exe" | grep -Fq '[$ORIGIN/../lib]' \
    || { echo "ERROR: expected DT_RPATH [\$ORIGIN/../lib] on $exe" >&2; exit 1; }
  ldd "$exe"
  if ldd "$exe" | grep -q "not found"; then
    echo "ERROR: unresolved library in $exe" >&2
    exit 1
  fi
done
ldd "$APPDIR/usr/bin/side2" | grep -Fq "$APPDIR/usr/bin/../lib/libSDL3.so.0" \
  || { echo "ERROR: side2 did not resolve bundled libSDL3.so.0" >&2; exit 1; }
ldd "$APPDIR/usr/bin/side2d" | grep -Fq "$APPDIR/usr/bin/../lib/libluajit-5.1.so.2" \
  || { echo "ERROR: side2d did not resolve bundled libluajit-5.1.so.2" >&2; exit 1; }
"$APPDIR/usr/bin/side2ctl" --help >/dev/null 2>&1 || true

echo "=== Bundled libraries ==="
ls -lh "$APPDIR/usr/lib/"

echo "=== Packing dist/side2-x86_64.AppImage ==="
mkdir -p "$ROOT/dist"
SQUASH="$BUILD/side2.squashfs"
rm -f "$SQUASH"
mksquashfs "$APPDIR" "$SQUASH" -root-owned -noappend -comp zstd -Xcompression-level 15 -quiet
OUT="$ROOT/dist/side2-x86_64.AppImage"
cat "$TOOLS/downloads/runtime-x86_64" "$SQUASH" > "$OUT"
chmod +x "$OUT"
ls -lh "$OUT"
sha256sum "$OUT"
