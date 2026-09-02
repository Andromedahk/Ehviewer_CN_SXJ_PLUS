#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: $0 <marketing-version> <build-number>" >&2
  exit 2
fi

version="$1"
build="$2"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]]; then
  echo "invalid marketing version: $version" >&2
  exit 2
fi
if [[ ! "$build" =~ ^[1-9][0-9]*$ ]]; then
  echo "invalid build number: $build" >&2
  exit 2
fi

script_dir="$(cd "$(dirname "$0")" && pwd)"
version_file="$script_dir/../Configurations/Version.xcconfig"

sed -E -i.bak "s/^MARKETING_VERSION[[:space:]]*=.*/MARKETING_VERSION = $version/; s/^CURRENT_PROJECT_VERSION[[:space:]]*=.*/CURRENT_PROJECT_VERSION = $build/" "$version_file"
rm -f "$version_file.bak"
echo "Updated iOS version to $version ($build)."
