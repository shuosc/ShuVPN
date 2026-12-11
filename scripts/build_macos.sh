#!/usr/bin/env bash
set -euo pipefail

project_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_directory"

# Keep release artifacts universal even if a future Flutter release changes the
# default to Apple-Silicon-only.
flutter config --no-enable-macos-arm64-only >/dev/null

app_version="$(sed -n 's/^version:[[:space:]]*//p' pubspec.yaml | head -n 1)"
if [[ ! "$app_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?\+[0-9]+$ ]]; then
  echo "pubspec.yaml must contain a version such as 0.5.4+2014." >&2
  exit 1
fi
version_name="${app_version%%+*}"

flutter build macos --release

app_path="build/macos/Build/Products/Release/ShuVPN.app"
for required_file in \
  Contents/MacOS/ShuVPN \
  Contents/Info.plist \
  Contents/Frameworks/FlutterMacOS.framework/FlutterMacOS \
  Contents/Resources/Assets.car; do
  if [[ ! -e "$app_path/$required_file" ]]; then
    echo "Missing bundle file: $app_path/$required_file" >&2
    exit 1
  fi
done

bundle_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$app_path/Contents/Info.plist")"
if [[ "$bundle_name" != "ShuVPN" ]]; then
  echo "Unexpected CFBundleName: $bundle_name (expected ShuVPN)." >&2
  exit 1
fi

minimum_system="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$app_path/Contents/Info.plist")"
if [[ "$minimum_system" != "12.0" ]]; then
  echo "Unexpected LSMinimumSystemVersion: $minimum_system (expected 12.0)." >&2
  exit 1
fi

architectures="$(lipo -archs "$app_path/Contents/MacOS/ShuVPN")"
for architecture in x86_64 arm64; do
  if ! grep -qw "$architecture" <<<"$architectures"; then
    echo "Missing $architecture architecture in universal binary: $architectures" >&2
    exit 1
  fi
done

entitlements_file="$(mktemp)"
trap 'rm -f "$entitlements_file"' EXIT
codesign -d --entitlements :- "$app_path" 2>/dev/null >"$entitlements_file"
for entitlement in \
  com.apple.security.app-sandbox \
  com.apple.security.network.client \
  com.apple.security.network.server; do
  value="$(/usr/libexec/PlistBuddy -c "Print :$entitlement" "$entitlements_file")"
  if [[ "$value" != "true" ]]; then
    echo "Required entitlement $entitlement is not enabled." >&2
    exit 1
  fi
done
if /usr/libexec/PlistBuddy -c 'Print :com.apple.security.get-task-allow' "$entitlements_file" 2>/dev/null | grep -qx true; then
  echo "Release bundle must not contain com.apple.security.get-task-allow." >&2
  exit 1
fi

codesign --verify --deep --strict --verbose=2 "$app_path"

mkdir -p build/release
archive_path="$project_directory/build/release/ShuVPN-v${version_name}-macos-universal.zip"
rm -f "$archive_path"
ditto -c -k --sequesterRsrc --keepParent "$app_path" "$archive_path"

echo "Runnable application: $project_directory/$app_path"
echo "Portable bundle: $archive_path"
echo "Architectures: $architectures"
