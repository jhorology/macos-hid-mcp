#!/bin/sh
set -eu

project_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
install_dir=${INSTALL_DIR:-"$HOME/.local/bin"}

swift build --package-path "$project_dir" -c release --product macos-hid-mcp
bin_dir=$(swift build --package-path "$project_dir" -c release --show-bin-path)

# SwiftPM のビルド成果物を保持するため、一時ファイルを strip する。
temp_dir=$(mktemp -d "${TMPDIR:-/tmp}/macos-hid-mcp.XXXXXX")
trap 'rm -rf "$temp_dir"' EXIT

cp "$bin_dir/macos-hid-mcp" "$temp_dir/macos-hid-mcp"
strip "$temp_dir/macos-hid-mcp"

mkdir -p "$install_dir"
install -m 755 "$temp_dir/macos-hid-mcp" "$install_dir/macos-hid-mcp"

printf 'Installed: %s\n' "$install_dir/macos-hid-mcp"
