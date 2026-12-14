#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -s)" != Darwin ]]; then
  echo "Build the app on macOS with Xcode Command Line Tools." >&2
  exit 1
fi

cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/target}"

# Use the architecture of the Mac running this script.
case "$(uname -m)" in
  arm64) target=aarch64-apple-darwin ;;
  x86_64) target=x86_64-apple-darwin ;;
  *) echo "Unsupported Mac architecture." >&2; exit 1 ;;
esac

cargo build --locked --release --target "$target" --bin snipping-tool
app="$PWD/dist/Snipping Tool.app"
install -d "$app/Contents/MacOS"
install -m 755 "$CARGO_TARGET_DIR/$target/release/snipping-tool" "$app/Contents/MacOS/snipping-tool"
install -m 644 macos/Info.plist "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict "$app"
printf '%s\n' "$app"
