#!/bin/sh
# ANTHROPIC_BASE_URL from the environment, launchd, Claude Code settings and shell rc files.
# Only hostnames are extracted and printed; API keys are never read.
cands=""
add() { [ -n "$1" ] && cands="$cands
$1"; }

add "${ANTHROPIC_BASE_URL:-}"
add "$(launchctl getenv ANTHROPIC_BASE_URL 2>/dev/null)"
for f in "$HOME/.claude/settings.json" "$HOME/.claude/settings.local.json" "$HOME/.claude.json"; do
  [ -f "$f" ] && add "$(grep -o '"ANTHROPIC_BASE_URL"[[:space:]]*:[[:space:]]*"[^"]*"' "$f" | sed 's/.*:[[:space:]]*"//; s/"$//')"
done
for f in "$HOME/.zshrc" "$HOME/.zprofile" "$HOME/.zshenv" "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.profile" "$HOME/.config/fish/config.fish"; do
  [ -f "$f" ] && add "$(grep -E '^[[:space:]]*(export[[:space:]]+|set[[:space:]]+-gx[[:space:]]+)?ANTHROPIC_BASE_URL' "$f" | grep -oE 'https?://[^"'"'"' ]+')"
done

hosts=$(printf '%s\n' "$cands" | grep -oE 'https?://[^/:"'"'"' ]+' | sed 's#https\{0,1\}://##' | sort -u)
s=0
notes=""
for h in $hosts; do
  case "$h" in
    api.anthropic.com|*.anthropic.com|localhost|127.0.0.1) hs=0 ;;
    *.cn|*aliyun*|*alibaba*|*deepseek*|*moonshot*|*kimi*|*zhipu*|*bigmodel*|*siliconflow*|*qiniu*|*volc*|*bytedance*|*baidu*|*tencent*|*minimax*|*api2d*|*aihubmix*|*claude-code*|*relay*|*proxy*|*mirror*)
      hs=1.0 ;;
    *) hs=0.6 ;;
  esac
  [ "$(echo "$hs > $s" | bc)" = 1 ] && s=$hs
  notes="${notes:+$notes, }$h"
done

echo "score=$s"
if [ -n "$notes" ]; then echo "detail=ANTHROPIC_BASE_URL host: $notes"; else echo "detail=Not set (official endpoint)"; fi
