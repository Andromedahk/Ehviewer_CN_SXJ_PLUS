#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
iOS_root="$(cd "$script_dir/.." && pwd)"
version_file="$iOS_root/Configurations/Version.xcconfig"
info_plist="$iOS_root/AppShell/Info.plist"
changelog="$iOS_root/CHANGELOG.md"
checklist="$iOS_root/Docs/发布检查表.md"

read_setting() {
  awk -F= -v key="$1" '$1 ~ "^[[:space:]]*" key "[[:space:]]*$" { value=$2; gsub(/^[[:space:]]+|[[:space:]]+$/, "", value); print value; exit }' "$version_file"
}

version="${1:-$(read_setting MARKETING_VERSION)}"
build="${2:-$(read_setting CURRENT_PROJECT_VERSION)}"

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]]; then
  echo "invalid marketing version: $version" >&2
  exit 1
fi
if [[ ! "$build" =~ ^[1-9][0-9]*$ ]]; then
  echo "invalid build number: $build" >&2
  exit 1
fi

for required_file in "$version_file" "$info_plist" "$changelog" "$checklist" "$iOS_root/Configurations/Internal.xcconfig"; do
  [[ -s "$required_file" ]] || { echo "missing release file: $required_file" >&2; exit 1; }
done

grep -Fq 'CFBundleShortVersionString' "$info_plist"
grep -Fq '$(MARKETING_VERSION)' "$info_plist"
grep -Fq '$(CURRENT_PROJECT_VERSION)' "$info_plist"
grep -Fq "## $version" "$changelog" || {
  echo "CHANGELOG.md has no section for version $version" >&2
  exit 1
}

echo "Release metadata is valid: $version ($build)."
