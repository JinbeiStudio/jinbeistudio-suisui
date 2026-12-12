#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# The cover as the TV mode's watchdog: when the app that started it dies without closing (quit, crash), it runs the
# restore command; stopped normally (a signal, as the session's close does), it runs nothing. A screen name matching
# no screen keeps it windowless, so nothing shows. Usage: cover_restore.sh <suisui-cover>
set -u
cover=$1
[[ -x $cover ]] || { echo "no $cover"; exit 77; }
dir=$(mktemp -d)
trap 'rm -rf $dir' EXIT
# The app dies: restore runs.
zsh -c "$cover 30 no-such-screen-for-tests /usr/bin/touch $dir/restored >/dev/null 2>&1 & sleep 1"
for i in {1..30}; do [[ -e $dir/restored ]] && break; sleep 0.1; done
[[ -e $dir/restored ]] || { echo "restore not run when the app died"; exit 1; }
# Closed normally: the cover is stopped and runs nothing.
zsh -c "$cover 30 no-such-screen-for-tests /usr/bin/touch $dir/wrong >/dev/null 2>&1 & p=\$!; sleep 1; kill \$p; wait \$p; sleep 0.5"
sleep 0.5
[[ ! -e $dir/wrong ]] || { echo "restore run after a normal stop"; exit 1; }
# Without a restore command and no screen, it still refuses to start (nothing to do).
$cover 1 no-such-screen-for-tests >/dev/null 2>&1 && { echo "started with nothing to do"; exit 1; }
echo "cover restores the TV mode when the app dies, and only then"
