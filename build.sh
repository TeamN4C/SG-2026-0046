#!/usr/bin/env bash
# Build an ASan-instrumented Chromium 152.0.7977.64 for reproducing
# CVE-2026-106393. The default output is
# ../../chromium-152-asan/src/out/asan/chrome.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
WORKSPACE=$(cd "$SCRIPT_DIR/../.." && pwd)

VERSION=152.0.7977.64
REVISION=506c834ecceaa943c5f41e6cfe7f68acb5c45346
SOURCE_URL=https://chromium.googlesource.com/chromium/src.git

CHECKOUT_ROOT=${CHECKOUT_ROOT:-$WORKSPACE/chromium-152-asan}
SRC=${SRC:-$CHECKOUT_ROOT/src}
OUT_DIR=${OUT_DIR:-$SRC/out/asan}
DEPOT_TOOLS=${DEPOT_TOOLS:-$WORKSPACE/depot_tools}
JOBS=${JOBS:-12}
MODE=${1:-build}

case "$MODE" in
  build|--check) ;;
  *)
    echo "Usage: $0 [--check]" >&2
    exit 2
    ;;
esac

if [ "$(uname -s)" != Linux ] || [ "$(uname -m)" != x86_64 ]; then
  echo "This build configuration supports Linux x86-64 only." >&2
  exit 2
fi

for command_name in git python3 readelf sha256sum; do
  if ! command -v "$command_name" >/dev/null 2>&1; then
    echo "Required command not found: $command_name" >&2
    exit 2
  fi
done

version_from_source() {
  local version_file=$SRC/chrome/VERSION
  if [ ! -f "$version_file" ]; then
    return 1
  fi
  awk -F= '
    $1 == "MAJOR" { major=$2 }
    $1 == "MINOR" { minor=$2 }
    $1 == "BUILD" { build=$2 }
    $1 == "PATCH" { patch=$2 }
    END {
      if (major == "" || minor == "" || build == "" || patch == "") exit 1;
      printf "%s.%s.%s.%s", major, minor, build, patch;
    }
  ' "$version_file"
}

verify_source() {
  local actual_revision actual_version
  if [ ! -d "$SRC/.git" ]; then
    echo "Chromium source checkout not found: $SRC" >&2
    return 1
  fi
  actual_revision=$(git -C "$SRC" rev-parse HEAD)
  actual_version=$(version_from_source)
  if [ "$actual_revision" != "$REVISION" ]; then
    echo "Source revision mismatch." >&2
    echo "  Expected: $REVISION" >&2
    echo "  Actual:   $actual_revision" >&2
    return 1
  fi
  if [ "$actual_version" != "$VERSION" ]; then
    echo "Source version mismatch: $actual_version" >&2
    return 1
  fi
}

verify_binary() {
  local chrome=$OUT_DIR/chrome
  local version_output
  verify_source
  if [ ! -x "$chrome" ]; then
    echo "ASan Chromium executable not found: $chrome" >&2
    return 1
  fi

  version_output=$($chrome --version 2>/dev/null)
  case "$version_output" in
    *"$VERSION"*) ;;
    *)
      echo "Built Chromium version mismatch: $version_output" >&2
      return 1
      ;;
  esac

  if ! readelf -Ws "$chrome" | awk '
      /__asan_version_mismatch_check|__asan_report_load/ { found=1 }
      END { exit !found }
    '; then
    echo "ASan runtime symbols were not found in the built binary." >&2
    return 1
  fi

  echo "Verified: $version_output"
  echo "Source revision: $REVISION"
  echo "ASan executable: $chrome"
  echo "SHA-256: $(sha256sum "$chrome" | awk '{print $1}')"
}

if [ "$MODE" = --check ]; then
  verify_binary
  exit 0
fi

if [ ! -d "$DEPOT_TOOLS/.git" ]; then
  echo "Downloading depot_tools: $DEPOT_TOOLS"
  if [ -e "$DEPOT_TOOLS" ]; then
    echo "The path exists, but it is not a depot_tools repository." >&2
    exit 2
  fi
  git clone https://chromium.googlesource.com/chromium/tools/depot_tools.git "$DEPOT_TOOLS"
fi
export PATH="$DEPOT_TOOLS:$PATH"
export DEPOT_TOOLS_UPDATE=0
export GCLIENT_PY3=1

mkdir -p "$CHECKOUT_ROOT"
if [ ! -d "$SRC/.git" ]; then
  if [ -e "$SRC" ]; then
    echo "The source path exists, but it is not a Git checkout: $SRC" >&2
    exit 2
  fi
  echo "Initializing the Chromium source checkout: $SRC"
  git clone --filter=blob:none --no-checkout "$SOURCE_URL" "$SRC"
fi

current_revision=$(git -C "$SRC" rev-parse HEAD 2>/dev/null || true)
if [ "$current_revision" != "$REVISION" ]; then
  if [ -n "$(git -C "$SRC" status --porcelain --untracked-files=no)" ]; then
    echo "The source checkout has local modifications; refusing to change its revision: $SRC" >&2
    exit 2
  fi
  echo "Fetching the Chromium $VERSION source revision."
  git -C "$SRC" fetch --depth=1 origin "$REVISION"
  git -C "$SRC" checkout --detach "$REVISION"
fi
verify_source

if [ ! -f "$CHECKOUT_ROOT/.gclient" ]; then
  (
    cd "$CHECKOUT_ROOT"
    gclient config --name src --unmanaged "$SOURCE_URL"
  )
fi

if [ "${SKIP_SYNC:-0}" != 1 ]; then
  echo "Synchronizing Chromium $VERSION dependencies."
  (
    cd "$CHECKOUT_ROOT"
    gclient sync --no-history --revision "src@$REVISION"
  )
else
  echo "SKIP_SYNC=1: skipping gclient sync."
fi

if [ "${INSTALL_DEPS:-0}" = 1 ]; then
  echo "Installing Linux build dependencies. sudo privileges may be required."
  "$SRC/build/install-build-deps.sh" --no-prompt
fi

GN_ARGS='is_asan=true
is_debug=false
is_component_build=false
dcheck_always_on=false
symbol_level=1
blink_symbol_level=0
v8_symbol_level=0
target_cpu="x64"
is_clang=true
use_lld=true
use_siso=false
use_remoteexec=false
chrome_pgo_phase=0
use_thin_lto=false
treat_warnings_as_errors=false
fatal_linker_warnings=false'

echo "Generating and building the ASan target: $OUT_DIR"
(
  cd "$SRC"
  gn gen "$OUT_DIR" --args="$GN_ARGS"
  autoninja -C "$OUT_DIR" -j "$JOBS" chrome
)

verify_binary

