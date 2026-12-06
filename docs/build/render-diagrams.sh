#!/usr/bin/env bash
# Render docs/diagrams/*.mmd -> *.png with mermaid-cli (system Chrome via puppeteer-config.json).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$HERE/../diagrams" || exit 1
fail=0
for f in *.mmd; do
  out="${f%.mmd}.png"
  w=1600; [ "$f" = "erd.mmd" ] && w=4000   # very wide diagram: render at native width so PDF zoom stays legible
  if npx --yes @mermaid-js/mermaid-cli@11.4.2 -p "$HERE/puppeteer-config.json" -i "$f" -o "$out" -b white -w $w -s 2 >/dev/null 2>"/tmp/mmd-$f.err"; then
    echo "OK   $out"
  else
    echo "FAIL $f"; head -6 "/tmp/mmd-$f.err"; fail=$((fail+1))
  fi
done
echo "failures: $fail"
