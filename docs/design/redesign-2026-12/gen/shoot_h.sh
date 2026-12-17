#!/bin/bash
# shoot_h.sh OUT.png FILE.dc.html... : local look at artboards side by side (no support.js; plain HTML)
out=$1; shift; S=/tmp/claude-1000/s/580792580353/scratchpad/shoot_h; mkdir -p $S
{ echo '<html><body style="margin:0;background:#333;display:flex;gap:20px;padding:20px;align-items:flex-start">'
  for f in "$@"; do sed -n '/<x-dc>/,/<\/x-dc>/p' "$f" | sed 's/<helmet>//;s/<\/helmet>//'; done
  echo '</body></html>'; } > $S/page.html
agent-browser open "file://$S/page.html" >/dev/null 2>&1
agent-browser set viewport $(( $# * 410 + 40 )) 900 >/dev/null 2>&1
sleep 1; agent-browser screenshot "$out" >/dev/null 2>&1; echo "$out"
