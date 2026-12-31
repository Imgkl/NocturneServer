#!/bin/sh
# Prints one version's entry from CHANGELOG.md; fails when the version has none. Usage: scripts/release-notes.sh v2026.12.0
set -eu
notes=$(awk -v tag="$1" '/^## /{on = ($2 == tag); next} on' "$(dirname "$0")/../CHANGELOG.md" | sed -e '/./,$!d')
[ -n "$notes" ] || { echo "CHANGELOG.md has no entry for $1" >&2; exit 1; }
printf '%s\n\nImages: `ghcr.io/imgkl/nocturneserver:%s`, and `%s-looker` for the looker\n' "$notes" "$1" "$1"
