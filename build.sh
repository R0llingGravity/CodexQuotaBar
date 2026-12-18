#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h}"
build_dir="$project_dir/.build"
app_dir="$project_dir/dist/CodexQuotaBar.app"
contents_dir="$app_dir/Contents"
sdk_path="$(xcrun --show-sdk-path)"

# Some macOS beta installations can temporarily leave the newest SDK one patch
# ahead of the installed Swift compiler. Prefer the stable SDK when available.
if [[ -d /Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk ]]; then
  sdk_path=/Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk
fi

mkdir -p "$build_dir/ModuleCache" "$contents_dir/MacOS" "$contents_dir/Resources"

swiftc \
  -O \
  -parse-as-library \
  -sdk "$sdk_path" \
  -target arm64-apple-macosx13.0 \
  -module-cache-path "$build_dir/ModuleCache" \
  -framework AppKit \
  -framework ServiceManagement \
  "$project_dir/Sources/UsageModels.swift" \
  "$project_dir/Sources/CodexAppServerClient.swift" \
  "$project_dir/Sources/StatusItemView.swift" \
  "$project_dir/Sources/AppDelegate.swift" \
  -o "$contents_dir/MacOS/CodexQuotaBar"

cp -X "$project_dir/Resources/Info.plist" "$contents_dir/Info.plist"
if [[ -f "$project_dir/Resources/AppIcon.icns" ]]; then
  cp -X "$project_dir/Resources/AppIcon.icns" "$contents_dir/Resources/AppIcon.icns"
fi
xattr -cr "$app_dir"
codesign --force --deep --sign - "$app_dir"
touch "$app_dir"

echo "$app_dir"
