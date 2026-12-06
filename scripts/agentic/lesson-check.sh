#!/usr/bin/env bash
# Check the Lesson line of every step section in a change's results.md.
# Usage: lesson-check.sh <results.md>
# Rules (blueprint/lessons.md "Lesson scan", change 44-lesson-triggers design.md):
#   section   starts at a "## Step " heading; its date is the YYYY-MM-DD in the heading
#   skipped   sections dated before SINCE are not judged; undated sections are judged
#   missing   every judged section has a "Lesson:" line ("- Lesson:" or bare)
#   trigger1  a line starting with "✗" (also "✗ → ✓") or "Iterations: <n>" with n > 1
#             fires trigger 1; then a bare "Lesson: none" fails. Any other Lesson text
#             passes: "none (trigger <n>: <reason>)" or "#<issue> <title>".
#             Triggers 2 to 6 are judgements; the skills check them, not this script.
# Output (stable, read by CI):
#   ✗ <file>: <heading>: <reason>                         one line per failure
#   Lesson check: failed                                  last line, exit 1
#   ✓ lesson lines: <file>: <c> checked, <s> skipped      on success, exit 0
# Exit 2 on usage error or missing file.
# Spec: lesson-capture (SC-LESSON-002-1..6), repo-checks (SC-CI-006-1).
set -eu

SINCE=2026-11-23

if [ $# -ne 1 ] || [ ! -f "$1" ]; then
  echo "usage: lesson-check.sh <results.md>" >&2
  exit 2
fi
file="$1"

awk -v file="$file" -v since="$SINCE" '
  function close_section() {
    if (heading == "") return
    if (skip) { skipped++; return }
    checked++
    if (!has_lesson) {
      print "✗ " file ": " heading ": missing Lesson line"; bad++
    } else if (bare_none && trig != "") {
      print "✗ " file ": " heading ": trigger 1 fired (" trig ") but Lesson: none has no reason"; bad++
    }
  }
  /^## / {
    close_section()
    heading = ""
    if ($0 !~ /^## Step /) next
    heading = $0; has_lesson = 0; bare_none = 0; trig = ""; skip = 0
    if (match($0, /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/)) {
      if (substr($0, RSTART, RLENGTH) < since) skip = 1
    }
    next
  }
  heading == "" { next }
  /^(- )?✗/ { if (trig == "") trig = "✗ line" }
  /Iterations: *[0-9]+/ {
    s = $0; sub(/.*Iterations: */, "", s); n = s + 0
    if (n > 1 && trig == "") trig = "Iterations " n
  }
  /^(- )?Lesson:/ {
    has_lesson = 1
    s = $0; sub(/^(- )?Lesson: */, "", s); sub(/ +$/, "", s)
    bare_none = (s == "none")
  }
  END {
    close_section()
    if (bad > 0) { print "Lesson check: failed"; exit 1 }
    printf "✓ lesson lines: %s: %d checked, %d skipped\n", file, checked, skipped
  }
' "$file"
