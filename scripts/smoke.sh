#!/bin/sh
# Runs the real app against the example project and checks that the pieces
# work together: the page loads in the project's stylesheet, an untouched
# file keeps its text, a link opens the file it leads to, and an edit
# changes one place in the markdown.
#
#   scripts/smoke.sh [path/to/Marque.app]
#
# The run stays in the background. To check typing it has to press real keys:
# it asks first, with an alert, and waits for you to click Start or Skip.
# With MARQUE_SMOKE_QUIET=1 it does not ask and leaves the typing out.
#
# The app that is tested is a copy of its own, so a Marque that is open is
# left alone.
#
# The document is handed to the app, which can then read the document and
# not the folder it is in. The run checks what that is like, then hands over
# the folder, checks everything else, and at the end opens the app a second
# time to see that the folder is still its to read.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP=${1:-$ROOT/build/Marque.app}
# `open` wants the whole path.
APP=$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")
RESULTS=$ROOT/build/smoke
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

rm -rf "$RESULTS"
mkdir -p "$RESULTS"

forget() {
  # The copy that was tested is not an app to open files with.
  if [ "$APP" != "$ROOT/build/Marque.app" ] && [ -x "$LSREGISTER" ]; then
    "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
  fi
}

verdict() {
  if [ ! -f "$RESULTS/report.json" ]; then
    echo "The app did not write a report." >&2
    exit 1
  fi
  cat "$RESULTS/report.json"
  echo
  if grep -q '"ok" : true' "$RESULTS/report.json"; then
    echo "Smoke test passed. Pictures are in $RESULTS"
  else
    echo "Smoke test FAILED. See the failures above." >&2
    exit 1
  fi
}

# A folder of the user's, as a project is: the app cannot read it until it
# is given. Not in this repository, so that nothing of this project is
# above the documents of the test.
# A new place every time: the app remembers the documents it had open, and
# with them the right to read them, which a first look must not have.
FIXTURES=$HOME/Library/Caches/marque-smoke
rm -rf "$FIXTURES"
WORK=$FIXTURES/$(date +%s)
OUT=$WORK/site/smoke-out
trap 'rm -rf "$FIXTURES"; forget' EXIT
mkdir -p "$WORK"
cp -R "$ROOT/Examples/site" "$WORK/site"
mkdir "$WORK/site/.git"
# A folder inside the project, which the app is given before the project.
mkdir "$WORK/site/drafts"
printf '# Deep\n\nA page in a folder of its own.\n' > "$WORK/site/drafts/deep.md"
# A folder for a person to allow in the panel, when one is there to ask.
mkdir "$WORK/panel"
printf '# Panel\n\nA page in the folder the panel opens on.\n' > "$WORK/panel/page.md"
# A folder next to the project, which the app is never given.
mkdir "$WORK/elsewhere"
printf '# Elsewhere\n\nA page the app was not given.\n' > "$WORK/elsewhere/page.md"
# And a stylesheet in it, which the app is handed by itself.
printf '.marque-document { outline: 3px dashed rgb(7, 8, 9); }\n' > "$WORK/elsewhere/extra.css"
# And one for the test to delete: it goes to the Trash, and the test takes
# it out of there again.
printf '/* A test file of Marque. Safe to delete. */\n' > "$WORK/elsewhere/doomed.css"

quiet=""
[ -n "${MARQUE_SMOKE_QUIET:-}" ] && quiet="--env MARQUE_SMOKE_QUIET=1"


wait_for() {
  # wait_for <file> <seconds>
  i=0
  while [ ! -f "$1" ] && [ "$i" -lt "$2" ]; do sleep 1; i=$((i + 1)); done
  [ -f "$1" ]
}

# The document, handed to the app as the Finder hands one over. Not in
# front: the Mac is in use.
# shellcheck disable=SC2086
open -n -g -a "$APP" \
  --env MARQUE_SMOKE_FILE="$WORK/site/index.md" --env MARQUE_SMOKE_OUT="$OUT" \
  --env MARQUE_SMOKE_FRESH=1 $quiet \
  "$WORK/site/index.md"

# Time for the app to come up. Then a folder inside the project, handed over
# the same way: the app says when it has looked at how that is. Then the
# project.
sleep 8
open -g -a "$APP" "$WORK/site/drafts"
wait_for "$WORK/site/drafts/.seen" 150 || echo "The app did not say it saw the folder inside the project." >&2
open -g -a "$APP" "$WORK/site"
# And the stylesheet from the folder the app is never given: the file alone,
# as the panel of Link Stylesheet… hands one over.
open -g -a "$APP" "$WORK/elsewhere/extra.css"
open -g -a "$APP" "$WORK/elsewhere/doomed.css"

if ! wait_for "$OUT/report.json" 330; then
  echo "The app did not finish. It may be waiting for an answer, or have no access." >&2
  pkill -f "$APP/Contents/MacOS/Marque" 2>/dev/null || true
  exit 1
fi
cp "$OUT"/* "$RESULTS/" 2>/dev/null || true
sleep 2

# A second time, with the document alone: the folder is remembered.
rm -f "$OUT/report.json"
open -n -g -a "$APP" \
  --env MARQUE_SMOKE_FILE="$WORK/site/index.md" --env MARQUE_SMOKE_OUT="$OUT" \
  --env MARQUE_SMOKE_EXPECT_ACCESS=1 --env MARQUE_SMOKE_QUIET=1 \
  "$WORK/site/index.md"
if wait_for "$OUT/report.json" 60; then
  cp "$OUT/report.json" "$RESULTS/report-second-launch.json"
else
  echo "The second launch of the app did not finish." >&2
  pkill -f "$APP/Contents/MacOS/Marque" 2>/dev/null || true
  exit 1
fi

verdict
if grep -q '"ok" : true' "$RESULTS/report-second-launch.json"; then
  echo "Second launch: the folder was still the app's to read."
  if grep -q '"rememberedTheStylesheet" : "checked"' "$RESULTS/report-second-launch.json"; then
    echo "Second launch: so was the stylesheet added from a folder it was never given."
  else
    echo "Second launch: the stylesheet added from a folder it was never given was NOT checked." >&2
    exit 1
  fi
else
  cat "$RESULTS/report-second-launch.json"
  echo "Second launch FAILED." >&2
  exit 1
fi
