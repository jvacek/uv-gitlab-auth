#!/usr/bin/env bash
# Fills in the cask template and loads it with Homebrew, failing on any warning, such as a deprecation.
# Usage: scripts/cask.sh <version> <sha256> <output file>, which Homebrew requires to be named uv-gitlab-auth.rb
set -euo pipefail

VERSION=${1:?usage: scripts/cask.sh <version> <sha256> <output file>}
SHA=${2:?usage: scripts/cask.sh <version> <sha256> <output file>}
OUT=${3:?usage: scripts/cask.sh <version> <sha256> <output file>}
cd "$(dirname "$0")/.."

mkdir -p "$(dirname "$OUT")"
sed -e "s/@VERSION@/$VERSION/" -e "s/@SHA256@/$SHA/" -e '/^# The release workflow/d' \
  packaging/uv-gitlab-auth.rb > "$OUT"

if ! warnings=$(HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_DEVELOPER=1 brew ruby \
  -e 'Cask::CaskLoader::FromPathLoader.new(ARGV[0]).load(config: nil)' "$OUT" 2>&1 >/dev/null) \
  || [[ -n $warnings ]]; then
  echo "Homebrew warned about the cask:" >&2
  echo "$warnings" >&2
  exit 1
fi
