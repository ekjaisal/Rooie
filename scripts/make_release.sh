#!/usr/bin/env bash

# Copyright © 2026 Jaisal E. K.
#
# This program is free software: you can redistribute it and/or modify it
# under the terms of the GNU Affero General Public License as published
# by the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program. If not, see <https://www.gnu.org/licenses/>.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
ZON_FILE="$REPO_ROOT/build.zig.zon"
REL_DIR="$REPO_ROOT/releases"
ZIG_OUT_DIR="$REPO_ROOT/zig-out"
GPG_BIN="${GPG:-gpg}"
TARGETS=(linux-x64 linux-arm64 macos-x64 macos-arm64 windows-x64)

fail() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

if [[ ! -f "$ZON_FILE" ]]; then
    fail "Could not find $ZON_FILE"
fi

VERSION_LINE="$(grep -m 1 -F '.version =' "$ZON_FILE" || true)"
if [[ -z "$VERSION_LINE" ]]; then
    fail "Could not find version in $ZON_FILE"
fi
VERSION="${VERSION_LINE#*=}"
VERSION="${VERSION//\"/}"
VERSION="${VERSION//,/}"
VERSION="${VERSION// /}"
VERSION="${VERSION//$'\t'/}"
VERSION="${VERSION//$'\r'/}"
if [[ -z "$VERSION" ]]; then
    fail "Could not read version from $ZON_FILE"
fi
printf 'Version detected: %s\n' "$VERSION"

for tool in tar sha256sum "$GPG_BIN"; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        fail "Required command not found: $tool"
    fi
done
if ! command -v zip >/dev/null 2>&1 && ! command -v python3 >/dev/null 2>&1; then
    fail "Required command not found: zip or python3"
fi

for target in "${TARGETS[@]}"; do
    bin_name="rooie"
    if [[ "$target" == "windows-x64" ]]; then
        bin_name="rooie.exe"
    fi
    artifact="$ZIG_OUT_DIR/$target/$bin_name"
    if [[ ! -f "$artifact" ]]; then
        fail "Missing build artifact: $artifact"
    fi
done

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/rooie-release.XXXXXX")"
cleanup() {
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT
trap 'exit 1' INT TERM

rm -rf "$REL_DIR"
mkdir -p "$REL_DIR" || fail "Failed to create release directory: $REL_DIR"

printf 'Building release archives...\n'
for target in "${TARGETS[@]}"; do
    printf 'Packaging %s...\n' "$target"
    bin_name="rooie"
    archive_ext="tar.gz"
    if [[ "$target" == "windows-x64" ]]; then
        bin_name="rooie.exe"
        archive_ext="zip"
    fi
    stage_dir="$TMP_DIR/stage-$target"
    mkdir -p "$stage_dir" || fail "Failed to create staging directory for $target"
    cp "$ZIG_OUT_DIR/$target/$bin_name" "$stage_dir/$bin_name" ||
        fail "Failed to stage $bin_name for $target"
    if [[ -f "$REPO_ROOT/NOTICE" ]]; then
        cp "$REPO_ROOT/NOTICE" "$stage_dir/NOTICE" ||
            fail "Failed to stage NOTICE for $target"
    fi
    if [[ -f "$REPO_ROOT/LICENSE" ]]; then
        cp "$REPO_ROOT/LICENSE" "$stage_dir/LICENSE" ||
            fail "Failed to stage LICENSE for $target"
    fi
    archive_name="rooie-v${VERSION}-${target}.${archive_ext}"
    archive_tmp="$TMP_DIR/$archive_name"
    if [[ "$archive_ext" == "tar.gz" ]]; then
        if ! (cd "$stage_dir" && tar -czf "$archive_tmp" *); then
            fail "tar failed while packaging $archive_name"
        fi
    elif command -v zip >/dev/null 2>&1; then
        if ! (cd "$stage_dir" && zip -q "$archive_tmp" *); then
            fail "zip failed while packaging $archive_name"
        fi
    else
        if ! (cd "$stage_dir" && python3 -m zipfile -c "$archive_tmp" *); then
            fail "zip creation failed while packaging $archive_name"
        fi
    fi
    mv "$archive_tmp" "$REL_DIR/$archive_name" ||
        fail "Failed to write $archive_name to $REL_DIR"
done

printf 'Generating SHA256SUMS...\n'
SUM_TMP="$TMP_DIR/SHA256SUMS"
if ! (cd "$REL_DIR" && sha256sum -b rooie* > "$SUM_TMP"); then
    fail "sha256sum failed while generating SHA256SUMS"
fi
mv "$SUM_TMP" "$REL_DIR/SHA256SUMS" ||
    fail "Failed to write $REL_DIR/SHA256SUMS"

printf 'Signing SHA256SUMS...\n'
SIG_PATH="$REL_DIR/SHA256SUMS.sig"
if ! "$GPG_BIN" --batch --yes --detach-sign --output "$SIG_PATH" "$REL_DIR/SHA256SUMS"; then
    rm -f "$SIG_PATH"
    fail "GPG signing failed for SHA256SUMS"
fi
if [[ ! -f "$SIG_PATH" ]]; then
    fail "GPG signing did not produce $SIG_PATH"
fi

printf '\nReleases created successfully in %s\n' "$REL_DIR"
