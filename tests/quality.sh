#!/bin/zsh
# Code quality checks, run by CI and before a commit: warnings as errors, clang's static analyzer, script and Lua syntax,
# licence tags, and nothing personal committed. Needs only the Xcode command-line tools and Homebrew's luajit.
set -uo pipefail
cd ${0:A:h:h}
fail=0
step() { echo "$1"; }
bad() { echo "  FAIL  $1"; fail=1; }
tmp=$(mktemp -d)
WARN=(-std=gnu11 -Wall -Wextra -Wno-unused-parameter -Werror -Iinclude)

step "compiler warnings"
clang $WARN -mmacosx-version-min=11.0 -Icore -fsyntax-only core/suisui_display.c core/suisui_session.c || bad "core"
clang -fobjc-arc -Wall -Werror -Iinclude -fsyntax-only overlays/webkit/suisui_webkit.m || bad "webkit overlay"
clang -fobjc-arc -Wall -Werror -Icore -fsyntax-only core/cover.m core/mode.m || bad "cover / mode tool"
clang $WARN -Icore -fsyntax-only tests/unit/*.c || bad "unit tests"

step "static analyzer"
for f in core/suisui_display.c core/suisui_session.c; do
  out=$(clang --analyze -Xanalyzer -analyzer-output=text -std=gnu11 -Iinclude -o $tmp/a.plist $f 2>&1)
  [[ -z $out ]] || { bad "$f"; echo $out | sed 's/^/        /' | head -30; }
done
out=$(clang --analyze -fobjc-arc -Xanalyzer -analyzer-output=text -Iinclude -o $tmp/b.plist overlays/webkit/suisui_webkit.m 2>&1)
[[ -z $out ]] || { bad "webkit overlay"; echo $out | sed 's/^/        /' | head -30; }

step "script syntax"
for f in $(git ls-files '*.sh'); do zsh -n $f || bad $f; done
for f in $(git ls-files '*.lua'); do luajit -bl $f >/dev/null || bad $f; done

step "Homebrew formula"
# The template filled in as tools/formula.py does, with stand-ins (no download): no marker left, valid Ruby.
python3 - $tmp/formula.rb <<'PY' || bad "formula: a marker isn't replaced as tools/formula.py does"
import re, sys
s = open('tools/formula.rb.in').read()
s = s.replace('@RESOURCES@\n', '  resource "x" do\n    url "https://example.invalid/x"\n    sha256 "0"\n  end\n')
s = s.replace('@OVERLAYS@\n', '    cp resource("x").cached_download, cb1/"downloads/x"\n')
for m in ('URL', 'SHA256', 'VERSION', 'FFMPEG_ARCHIVE', 'LIBPLACEBO_ARCHIVE'):
    s = s.replace(f'@{m}@', 'x')
open(sys.argv[1], 'w').write(s)
left = re.findall(r'@[A-Z0-9_]+@', s)
if left: print('        left:', ' '.join(left)); sys.exit(1)
PY
ruby -c $tmp/formula.rb >/dev/null || bad "formula template doesn't make valid Ruby"

step "licence tags"
for f in $(git ls-files 'core/*' 'include/*' 'overlays/*' 'engines/cb1/*.c' 'engines/cb1/test/*' 'tests/*.c' 'tests/*.m' \
           'tests/**/*.c' 'tests/**/*.m' 'players/mpv/*.lua' | grep -E '\.(c|h|m|lua)$'); do
  head -2 $f | grep -q SPDX-License-Identifier || bad "$f has no SPDX licence tag"
done

step "nothing personal"
leaks=$(git grep -nIE '/Users/[a-z]|192\.168\.[0-9]+\.[0-9]+|[A-Za-z0-9._%+-]+@(me|icloud|gmail)\.com' -- . \
        ':!research/journal.md' ':!research/live-run-example.txt' ':!tests/quality.sh' | head)
[[ -z $leaks ]] || { bad "personal details"; echo $leaks | sed 's/^/        /'; }

rm -rf $tmp
(( fail == 0 )) && echo "all checks passed"
exit $fail
