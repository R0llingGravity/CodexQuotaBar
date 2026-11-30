#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h}"
build_dir="$project_dir/.build"
sdk_path="$(xcrun --show-sdk-path)"

if [[ -d /Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk ]]; then
  sdk_path=/Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk
fi

mkdir -p "$build_dir/ModuleCache"

swiftc \
  -O \
  -parse-as-library \
  -sdk "$sdk_path" \
  -target arm64-apple-macosx13.0 \
  -module-cache-path "$build_dir/ModuleCache" \
  "$project_dir/Sources/UsageModels.swift" \
  "$project_dir/Tests/UsageModelsTests.swift" \
  -o "$build_dir/UsageModelsTests"

"$build_dir/UsageModelsTests"
