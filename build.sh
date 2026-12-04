#!/usr/bin/env bash
# Prepare the exact Chrome for Testing binary verified with the full chain.
# This exploit uses fixed code and vtable offsets, so it is not compatible
# with a Chromium binary rebuilt from the same source using arbitrary settings.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
WORKSPACE=$(cd "$SCRIPT_DIR/../.." && pwd)

VERSION=152.0.7977.64
PLATFORM=linux64
PACKAGE=chrome-linux64
URL="https://storage.googleapis.com/chrome-for-testing-public/$VERSION/$PLATFORM/$PACKAGE.zip"
EXPECTED_ARCHIVE_SHA256=8b592f066af71f054aab2cc80fc26f73c775c6d44ebb99d16ade924b24756c2e
EXPECTED_CHROME_SHA256=3ed7df7904694145caf8da676d053f68300e8d2778a507e27b15f142c4efd0af

ARCHIVE=${ARCHIVE:-$WORKSPACE/chrome-$VERSION-linux64.zip}
INSTALL_ROOT=${INSTALL_ROOT:-$WORKSPACE/chrome-$VERSION}
CHROME="$INSTALL_ROOT/$PACKAGE/chrome"
MODE=${1:-build}

case "$MODE" in
  build|--check) ;;
  *)
    echo "Usage: $0 [--check]" >&2
    exit 2
    ;;
esac

if [ "$(uname -s)" != Linux ] || [ "$(uname -m)" != x86_64 ]; then
  echo "This target supports Linux x86-64 only." >&2
  exit 2
fi

for command_name in sha256sum unzip; do
  if ! command -v "$command_name" >/dev/null 2>&1; then
    echo "Required command not found: $command_name" >&2
    exit 2
  fi
done

sha256_of() {
  sha256sum "$1" | awk '{print $1}'
}

verify_archive() {
  local actual
  actual=$(sha256_of "$ARCHIVE")
  if [ "$actual" != "$EXPECTED_ARCHIVE_SHA256" ]; then
    echo "Package SHA-256 mismatch." >&2
    echo "  File:     $ARCHIVE" >&2
    echo "  Expected: $EXPECTED_ARCHIVE_SHA256" >&2
    echo "  Actual:   $actual" >&2
    return 1
  fi
}

verify_chrome() {
  local actual version_output
  if [ ! -x "$CHROME" ]; then
    echo "Chrome executable not found: $CHROME" >&2
    return 1
  fi

  actual=$(sha256_of "$CHROME")
  if [ "$actual" != "$EXPECTED_CHROME_SHA256" ]; then
    echo "Chrome SHA-256 does not match the binary verified with the full chain." >&2
    echo "  Expected: $EXPECTED_CHROME_SHA256" >&2
    echo "  Actual:   $actual" >&2
    return 1
  fi

  version_output=$($CHROME --version 2>/dev/null)
  case "$version_output" in
    *"$VERSION"*) ;;
    *)
      echo "Chrome version mismatch: $version_output" >&2
      return 1
      ;;
  esac

  echo "Verified: $version_output"
  echo "Executable: $CHROME"
  echo "SHA-256: $actual"
}

if [ "$MODE" = --check ]; then
  verify_chrome
  exit 0
fi

if [ -x "$CHROME" ]; then
  verify_chrome
  exit 0
fi

if [ -e "$INSTALL_ROOT" ]; then
  echo "The install path exists, but it does not contain a verifiable Chrome binary: $INSTALL_ROOT" >&2
  echo "Refusing to overwrite the existing files." >&2
  exit 2
fi

mkdir -p "$(dirname "$ARCHIVE")"
DOWNLOAD_TMP=''
EXTRACT_TMP=''
cleanup() {
  if [ -n "$DOWNLOAD_TMP" ] && [ -e "$DOWNLOAD_TMP" ]; then
    rm -f -- "$DOWNLOAD_TMP"
  fi
  if [ -n "$EXTRACT_TMP" ] && [ -d "$EXTRACT_TMP" ]; then
    rm -rf -- "$EXTRACT_TMP"
  fi
}
trap cleanup EXIT INT TERM

if [ -f "$ARCHIVE" ]; then
  echo "Using the existing package: $ARCHIVE"
  verify_archive
else
  DOWNLOAD_TMP=$(mktemp "$(dirname "$ARCHIVE")/.chrome-$VERSION.XXXXXX.zip")
  echo "Downloading Chrome for Testing $VERSION."
  echo "URL: $URL"
  if command -v curl >/dev/null 2>&1; then
    curl --fail --location --retry 3 --output "$DOWNLOAD_TMP" "$URL"
  elif command -v wget >/dev/null 2>&1; then
    wget --output-document="$DOWNLOAD_TMP" "$URL"
  else
    echo "curl or wget is required." >&2
    exit 2
  fi

  actual_download_sha=$(sha256_of "$DOWNLOAD_TMP")
  if [ "$actual_download_sha" != "$EXPECTED_ARCHIVE_SHA256" ]; then
    echo "Downloaded package SHA-256 mismatch." >&2
    echo "  Expected: $EXPECTED_ARCHIVE_SHA256" >&2
    echo "  Actual:   $actual_download_sha" >&2
    exit 1
  fi
  mv "$DOWNLOAD_TMP" "$ARCHIVE"
  DOWNLOAD_TMP=''
fi

EXTRACT_TMP=$(mktemp -d "$WORKSPACE/.chrome-$VERSION.extract.XXXXXX")
unzip -q "$ARCHIVE" -d "$EXTRACT_TMP"

extracted_chrome="$EXTRACT_TMP/$PACKAGE/chrome"
extracted_sha=$(sha256_of "$extracted_chrome")
if [ "$extracted_sha" != "$EXPECTED_CHROME_SHA256" ]; then
  echo "Extracted Chrome SHA-256 mismatch." >&2
  exit 1
fi

mkdir "$INSTALL_ROOT"
mv "$EXTRACT_TMP/$PACKAGE" "$INSTALL_ROOT/"
verify_chrome

