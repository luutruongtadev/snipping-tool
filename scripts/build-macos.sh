#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -s)" != Darwin ]]; then
  echo "Build the app on macOS with Xcode Command Line Tools." >&2
  exit 1
fi

if ! command -v cargo >/dev/null 2>&1; then
  rust_bin="${CARGO_HOME:-$HOME/.cargo}/bin"
  if [[ ! -x "$rust_bin/cargo" ]]; then
    echo "Cargo was not found. Install Rust using https://rustup.rs, then rerun this script." >&2
    exit 1
  fi
  export PATH="$rust_bin:$PATH"
fi

cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/target}"

case "${1:-}" in
  "")
    case "$(uname -m)" in
      arm64) targets=(aarch64-apple-darwin) ;;
      x86_64) targets=(x86_64-apple-darwin) ;;
      *) echo "Unsupported Mac architecture." >&2; exit 1 ;;
    esac
    ;;
  --universal) targets=(aarch64-apple-darwin x86_64-apple-darwin) ;;
  *) echo "Usage: $0 [--universal]" >&2; exit 1 ;;
esac

binaries=()
for target in "${targets[@]}"; do
  cargo build --locked --release --target "$target" --bin snipping-tool
  binaries+=("$CARGO_TARGET_DIR/$target/release/snipping-tool")
done

app="$PWD/dist/Snipping Tool.app"
executable="$app/Contents/MacOS/snipping-tool"
plist="$app/Contents/Info.plist"
install -d "$app/Contents/MacOS" "$app/Contents/Resources"
if [[ "${#binaries[@]}" == 1 ]]; then
  install -m 755 "${binaries[0]}" "$executable"
else
  xcrun lipo -create "${binaries[@]}" -output "$executable"
  chmod 755 "$executable"
  xcrun lipo "$executable" -verify_arch arm64 x86_64
fi
install -m 644 macos/Info.plist "$plist"
if [[ -n "${SNIPPING_TOOL_VERSION:-}" ]]; then
  /usr/bin/plutil -replace CFBundleShortVersionString -string "$SNIPPING_TOOL_VERSION" "$plist"
fi
if [[ -n "${SNIPPING_TOOL_BUILD_NUMBER:-}" ]]; then
  /usr/bin/plutil -replace CFBundleVersion -string "$SNIPPING_TOOL_BUILD_NUMBER" "$plist"
fi
install -m 644 macos/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
signing_identity="${SNIPPING_TOOL_SIGN_IDENTITY:--}"
/usr/bin/codesign --force --sign "$signing_identity" "$app"
/usr/bin/codesign --verify --strict "$app"
printf '%s\n' "$app"
