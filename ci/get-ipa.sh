#!/bin/bash
# Скачивает собранный IPA из Actions и распаковывает. usage: get-ipa.sh ARTIFACT_ID КАТАЛОГ
set -euo pipefail
mkdir -p "$2"
gh api "repos/$GITHUB_REPOSITORY/actions/artifacts/$1/zip" > "$2/a.zip"
cd "$2"
ditto -x -k a.zip .
inner="$(find . -maxdepth 1 -name '*.ipa' -print -quit)"
if [ -n "$inner" ]; then ditto -x -k "$inner" .; fi
ls -d Payload/KOReader.app
