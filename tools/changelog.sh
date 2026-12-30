#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Prints a version's section of CHANGELOG.md, the release's notes; fails when it has none.
set -euo pipefail
notes=$(awk -v v="## $1" '$0 == v {on = 1; next} /^## / {on = 0} on' "$(dirname "$0")/../CHANGELOG.md")
[[ -n ${notes//[[:space:]]/} ]] || { echo "CHANGELOG.md has nothing for $1" >&2; exit 1; }
printf '%s\n' "$notes"
