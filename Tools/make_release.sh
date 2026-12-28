#!/bin/bash
# Builds the app for both kinds of Mac, and zips it into build/release for a GitHub release.
set -euo pipefail
cd "$(dirname "$0")/.."
UNIVERSAL=1 Tools/make_app.sh build/release
zip="build/release/HX-Effects-Editor-$(cat VERSION).zip"
rm -f "$zip"
ditto -c -k --keepParent "build/release/HX-Effects Editor.app" "$zip"
echo "$zip"
