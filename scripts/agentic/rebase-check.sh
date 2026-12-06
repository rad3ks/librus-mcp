#!/usr/bin/env bash
# Checks for the rebase step of a PR branch onto main.
# Usage: rebase-check.sh behind [<base>]
#        rebase-check.sh breaking [<base>]
#        rebase-check.sh conflicts [--resolve]
# <base> defaults to origin/main. Rules (blueprint/rebase.md, change 43-rebase-step design.md):
#   behind     passes when <base> is an ancestor of HEAD; otherwise lists the
#              commits HEAD is missing and the fix command
#   breaking   fails when a commit in HEAD..<base> carries the Conventional Commit
#              breaking signal: "<type>(<scope>)!:" subject or a "BREAKING CHANGE:" /
#              "BREAKING-CHANGE:" footer line. Other breaking changes are the agent's
#              judgement, not this script's.
#   conflicts  classifies every conflict hunk of the unmerged files. Append-only = the
#              hunk has a "|||||||" base section (diff3 / zdiff3 style) and it is empty.
#              With --resolve and only append-only hunks, each hunk becomes the
#              "<<<<<<<" side (main during a rebase) followed by the ">>>>>>>" side
#              (the branch). Nothing is written unless every hunk is append-only;
#              nothing is staged.
# Output (stable):
#   ✓ <message>                                   success lines, exit 0
#   ✗ <message>                                   one line per failure, exit 1
# Exit 2 on usage error or outside a git work tree.
# Spec: pr-rebase (SC-REBASE-002-1..2, SC-REBASE-003-1..2, SC-REBASE-004-1..3), repo-checks (SC-CI-007-1..2).
set -eu

FIX="git fetch origin && git -c merge.conflictStyle=diff3 rebase origin/main"

usage() {
  echo "usage: rebase-check.sh behind [<base>] | breaking [<base>] | conflicts [--resolve]" >&2
  exit 2
}

[ $# -ge 1 ] || usage
mode="$1"; shift
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "rebase-check.sh: not in a git work tree" >&2; exit 2; }

case "$mode" in
  behind)
    [ $# -le 1 ] || usage
    base="${1:-origin/main}"
    git rev-parse --verify -q "$base^{commit}" >/dev/null || { echo "rebase-check.sh: unknown base $base" >&2; exit 2; }
    if git merge-base --is-ancestor "$base" HEAD; then
      echo "✓ up to date with $base"
      exit 0
    fi
    n="$(git rev-list --count "HEAD..$base")"
    if [ "$n" -eq 1 ]; then w=commit; else w=commits; fi
    echo "✗ behind $base: $n $w missing"
    git log --format='  %h %s' "HEAD..$base"
    echo "Fix: $FIX"
    exit 1
    ;;

  breaking)
    [ $# -le 1 ] || usage
    base="${1:-origin/main}"
    git rev-parse --verify -q "$base^{commit}" >/dev/null || { echo "rebase-check.sh: unknown base $base" >&2; exit 2; }
    n=0; bad=0
    for c in $(git rev-list "HEAD..$base"); do
      n=$((n + 1))
      subject="$(git log -1 --format=%s "$c")"
      if printf '%s\n' "$subject" | grep -qE '^[a-z]+(\([^)]*\))?!:' \
        || git log -1 --format=%b "$c" | grep -qE '^BREAKING[ -]CHANGE:'; then
        echo "✗ breaking: $(git rev-parse --short "$c") $subject"
        bad=$((bad + 1))
      fi
    done
    if [ "$bad" -gt 0 ]; then
      echo "Rebase check: $bad breaking commits from $base, stop and ask the human"
      exit 1
    fi
    echo "✓ no breaking commits: $n incoming from $base"
    exit 0
    ;;

  conflicts)
    resolve=0
    if [ $# -eq 1 ] && [ "$1" = "--resolve" ]; then resolve=1
    elif [ $# -ne 0 ]; then usage; fi
    cd "$(git rev-parse --show-toplevel)"
    files="$(git diff --name-only --diff-filter=U)"
    if [ -z "$files" ]; then
      echo "✓ no conflicts"
      exit 0
    fi
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    report="$tmp/report"; : > "$report"
    status=0; i=0
    # Pass 1: classify every file and build its resolution; write nothing yet.
    while IFS= read -r f; do
      i=$((i + 1))
      awk -v file="$f" -v out="$tmp/$i" '
        function plural(n) { return n == 1 ? "hunk" : "hunks" }
        /^<<<<<<<( |$)/ && state == 0 { state = 1; hunks++; ours = ""; base = ""; theirs = ""; has_base = 0; text = $0 "\n"; next }
        /^\|\|\|\|\|\|\|( |$)/ && state == 1 { state = 2; has_base = 1; text = text $0 "\n"; next }
        /^=======$/ && (state == 1 || state == 2) { state = 3; text = text $0 "\n"; next }
        /^>>>>>>>( |$)/ && state == 3 {
          text = text $0 "\n"; state = 0
          if (!has_base) {
            print "✗ " file ": hunk " hunks " has no base section; rebase again with merge.conflictStyle=diff3"; bad++
          } else if (base != "") {
            print "✗ " file ": hunk " hunks " changes lines from the base"
            n = split(text, l, "\n"); for (k = 1; k < n; k++) print "    " l[k]
            bad++
          } else {
            printf "%s%s", ours, theirs > out
          }
          next
        }
        state == 1 { ours = ours $0 "\n"; text = text $0 "\n"; next }
        state == 2 { base = base $0 "\n"; text = text $0 "\n"; next }
        state == 3 { theirs = theirs $0 "\n"; text = text $0 "\n"; next }
        { print > out }
        END {
          if (state != 0) { print "✗ " file ": unterminated conflict hunk"; bad++ }
          if (bad > 0) exit 1
          if (hunks == 0) { print "✗ " file ": unmerged but has no conflict markers"; exit 1 }
          printf "%d %s\n", hunks, plural(hunks) > (out ".n")
        }
      ' "$f" >> "$report" || status=1
    done <<EOF
$files
EOF
    if [ "$status" -ne 0 ]; then
      cat "$report"
      echo "Rebase check: conflicts are not append-only, stop and show the hunks to the human"
      exit 1
    fi
    # Pass 2: every hunk is append-only.
    i=0
    while IFS= read -r f; do
      i=$((i + 1))
      count="$(cat "$tmp/$i.n")"
      if [ "$resolve" -eq 1 ]; then
        cat "$tmp/$i" > "$f"
        echo "✓ resolved: $f: ${count% *} append-only ${count#* }, main first"
      else
        echo "✓ append-only: $f: $count"
      fi
    done <<EOF
$files
EOF
    exit 0
    ;;

  *) usage ;;
esac
