#!/bin/bash
# Builds the plugin ZIP, updates public.xml and publishes a GitHub release.
# Usage: ./release.sh <version>    e.g. ./release.sh 1.0.1
set -euo pipefail

VER=${1:?usage: ./release.sh <version>}
REPO=majko96/lms-plugin-podmaz
ZIP=dist/Podmaz-$VER.zip

cd "$(dirname "$0")"
[ -z "$(git status --porcelain)" ] || { echo "Commit your changes first"; exit 1; }

# Version in both XML files
sed -i '' -E "s#<version>[^<]*</version>#<version>$VER</version>#" src/install.xml
sed -i '' -E "s#version=\"[0-9.]+\"#version=\"$VER\"#; s#download/[^/]+/Podmaz-[^<]+\.zip#download/$VER/Podmaz-$VER.zip#" public.xml

# The ZIP has install.xml at its root, as LMS expects
rm -f "$ZIP"; mkdir -p dist
(cd src && COPYFILE_DISABLE=1 zip -9qr "../$ZIP" . -x '*.DS_Store')

SHA=$(shasum -a 1 "$ZIP" | cut -d ' ' -f 1)
sed -i '' -E "s#<sha>[^<]*</sha>#<sha>$SHA</sha>#" public.xml

git commit -qm "Release $VER" src/install.xml public.xml
git tag "$VER"
git push -q origin HEAD "$VER"
gh release create "$VER" "$ZIP" --repo "$REPO" --title "$VER" --notes "Podmaz $VER"

echo "Released $VER (sha1 $SHA)"
