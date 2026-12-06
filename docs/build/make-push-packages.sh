#!/usr/bin/env bash
# FlexPass - generates push packages for the team members.
#
# Classifies every uncommitted file in the working directory (changed + new, not
# ignored by .gitignore) by role; copies each package under ~/Desktop/flexpass-packages/<package>/
# WITH THE SAME RELATIVE PATHS and creates flexpass-<package>.zip.
#
# Usage:
#   bash docs/build/make-push-packages.sh --dry-run     # writes nothing, shows the counts
#   bash docs/build/make-push-packages.sh --dry-run -v  # also prints the file list
#   bash docs/build/make-push-packages.sh               # actually copies and zips
#
# Environment variable: OUT_DIR (default ~/Desktop/flexpass-packages)
# This script never writes to git (no add/commit/push); it only reads and copies.

set -euo pipefail

DRY=0
VERBOSE=0
for a in "$@"; do
  case "$a" in
    --dry-run) DRY=1 ;;
    -v|--verbose) VERBOSE=1 ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $a" >&2; exit 2 ;;
  esac
done

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT_DIR="${OUT_DIR:-$HOME/Desktop/flexpass-packages}"
cd "$ROOT"

# Package names (push order): number-name
PACKAGES="01-mustafa 02-kadir 03-yagiz 04-ismet 05-batuhan 06-huseyin 07-yunus 08-mustafa"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
for p in $PACKAGES; do : > "$TMP/$p.txt"; done
: > "$TMP/EXCLUDED.txt"
: > "$TMP/UNMATCHED.txt"
: > "$TMP/DELETED.txt"

# Pick a package by file path. Output: package name | EXCLUDED | UNMATCHED
classify() {
  case "$1" in
    # --- Never packaged (secrets, cache, binary video, test outputs) ---
    .env|.env.*|*/.env|*/.env.*|*.env|*.local.md|*/node_modules/*|docs/build/.cache/*|*.mp4|*.log|supabase/.temp/*|supabase/.branches/*)
      echo EXCLUDED ;;
    docs/build/e2e/blocks.json|docs/build/e2e/run.out|docs/build/e2e/run2.out|docs/build/e2e/run-extra.out.json)
      echo EXCLUDED ;;

    # --- 01 Mustafa (first): repository scaffolding files ---
    .gitignore|README.md|PLAN.md|docs/report/_BRIEF.md) echo 01-mustafa ;;

    # --- 02 Kadir: backend ---
    supabase/migrations/20261202*|supabase/functions/*|supabase/config.toml|supabase/setup/*) echo 02-kadir ;;
    docs/report/5.8-*) echo 02-kadir ;;
    docs/diagrams/erd*) echo 02-kadir ;;

    # --- 03 Yagiz: frontend + screenshots ---
    public/*|docs/screenshots/*) echo 03-yagiz ;;

    # --- 04 Ismet: architecture/design ---
    docs/report/5.7-*) echo 04-ismet ;;
    docs/diagrams/architecture.*|docs/diagrams/component.*|docs/diagrams/deployment.*|docs/diagrams/class-diagram.*) echo 04-ismet ;;
    docs/diagrams/seq-*|docs/diagrams/dfd-*|docs/diagrams/state-*) echo 04-ismet ;;

    # --- 05 Batuhan: project management ---
    docs/report/5.5-*) echo 05-batuhan ;;
    docs/diagrams/wbs.*|docs/diagrams/pert.*|docs/diagrams/gantt.*) echo 05-batuhan ;;

    # --- 06 Huseyin: value/finance ---
    docs/report/5.3-*|docs/report/5.9-*|docs/report/5.10-*|docs/report/5.11-*) echo 06-huseyin ;;

    # --- 07 Yunus Emre: test/QA ---
    supabase/tests/*) echo 07-yunus ;;
    docs/build/e2e/run-e2e.mjs|docs/build/e2e/run-extra.mjs|docs/build/e2e/package.json|docs/build/e2e/package-lock.json) echo 07-yunus ;;
    docs/report/5.6-*|docs/report/5.12-*) echo 07-yunus ;;
    docs/diagrams/activity-*) echo 07-yunus ;;

    # --- 08 Mustafa (last): remaining report sections, build, PDF, presentation, video ---
    docs/report/5.1-*|docs/report/5.2-*|docs/report/5.4-*|docs/report/5.13-*|docs/report/5.14-*|docs/report/5.15-*) echo 08-mustafa ;;
    docs/report/references.md|docs/report/survey-google-form.md) echo 08-mustafa ;;
    docs/diagrams/fishbone.*|docs/diagrams/use-case.*) echo 08-mustafa ;;
    docs/build/build-report.py|docs/build/render-diagrams.sh|docs/build/puppeteer-config.json|docs/build/make-push-packages.sh) echo 08-mustafa ;;
    docs/build/FlexPass_Report.html|docs/build/FlexPass_Report.pdf) echo 08-mustafa ;;
    docs/presentation/*|docs/video/*) echo 08-mustafa ;;

    *) echo UNMATCHED ;;
  esac
}

# Changed + new (non-ignored) files; deleted ones handled separately
while IFS= read -r f; do
  [ -z "$f" ] && continue
  [ -e "$f" ] || continue
  # Extra safety: never include anything that git ignores
  if git check-ignore -q -- "$f"; then echo "$f" >> "$TMP/EXCLUDED.txt"; continue; fi
  c="$(classify "$f")"
  case "$c" in
    EXCLUDED) echo "$f" >> "$TMP/EXCLUDED.txt" ;;
    UNMATCHED) echo "$f" >> "$TMP/UNMATCHED.txt"; echo "$f" >> "$TMP/08-mustafa.txt" ;;
    *) echo "$f" >> "$TMP/$c.txt" ;;
  esac
done < <( { git ls-files -m; git ls-files -o --exclude-standard; } | sort -u )

git ls-files -d | sort -u > "$TMP/DELETED.txt"

echo "Mode: $([ $DRY = 1 ] && echo DRY-RUN || echo REAL)   Output: $OUT_DIR"
echo "----------------------------------------------"
total=0
for p in $PACKAGES; do
  n=$(wc -l < "$TMP/$p.txt" | tr -d ' ')
  total=$((total + n))
  printf '%-14s %4s files\n' "$p" "$n"
  if [ $VERBOSE = 1 ]; then sed 's/^/    /' "$TMP/$p.txt"; fi
done
echo "----------------------------------------------"
printf '%-14s %4s files\n' "TOTAL" "$total"
printf 'Excluded (secrets/cache/output): %s\n' "$(wc -l < "$TMP/EXCLUDED.txt" | tr -d ' ')"
if [ -s "$TMP/EXCLUDED.txt" ]; then sed 's/^/    /' "$TMP/EXCLUDED.txt"; fi
printf 'Unmatched (given to package 08-mustafa): %s\n' "$(wc -l < "$TMP/UNMATCHED.txt" | tr -d ' ')"
if [ -s "$TMP/UNMATCHED.txt" ]; then sed 's/^/    /' "$TMP/UNMATCHED.txt"; fi
if [ -s "$TMP/DELETED.txt" ]; then
  echo "WARNING: tracked files were deleted (written as _DELETED.txt in the packages; run 'git rm' by hand):"
  sed 's/^/    /' "$TMP/DELETED.txt"
fi

# Secret check: any forbidden pattern in the packages?
bad=$(cat "$TMP"/0*.txt | grep -E '(^|/)\.env|\.local\.md$|node_modules/|\.cache/|\.mp4$|(^|/)[^/]*secret[^/]*$|(^|/)service_role[^/]*$' || true)
if [ -n "$bad" ]; then echo "ERROR: forbidden files in the packages:"; echo "$bad"; exit 1; fi

if [ $DRY = 1 ]; then
  echo "(dry-run: no file was copied or zipped)"
  exit 0
fi

mkdir -p "$OUT_DIR"
for p in $PACKAGES; do
  dest="$OUT_DIR/$p"
  rm -rf "$dest" "$OUT_DIR/flexpass-$p.zip"
  mkdir -p "$dest"
  while IFS= read -r f; do
    [ -z "$f" ] && continue
    mkdir -p "$dest/$(dirname "$f")"
    cp -p "$f" "$dest/$f"
  done < "$TMP/$p.txt"
  # File list for manual checking (NOT copied into the repository)
  cp "$TMP/$p.txt" "$dest/_FILES.txt"
  if [ -s "$TMP/DELETED.txt" ]; then cp "$TMP/DELETED.txt" "$dest/_DELETED.txt"; fi
  (cd "$OUT_DIR" && zip -qr "flexpass-$p.zip" "$p")
  echo "OK  $p -> $OUT_DIR/flexpass-$p.zip"
done
echo "NOTE: _FILES.txt / _DELETED.txt are helper files inside the packages; do NOT copy or add them to the repository."
