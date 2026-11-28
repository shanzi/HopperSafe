#!/bin/sh
# Proxy settings: macOS system proxy, shell env, git, and running proxy clients.
s=0
notes=""
bump() { [ "$(echo "$1 > $s" | bc)" = 1 ] && s=$1; notes="${notes:+$notes; }$2"; }

sys=$(scutil --proxy 2>/dev/null)
if printf '%s' "$sys" | grep -qE '(HTTPEnable|HTTPSEnable|SOCKSEnable|ProxyAutoConfigEnable) : 1'; then
  host=$(printf '%s' "$sys" | awk '/(HTTPS|HTTP|SOCKS)Proxy :/ {print $3; exit}')
  port=$(printf '%s' "$sys" | awk '/(HTTPS|HTTP|SOCKS)Port :/ {print $3; exit}')
  case "$port" in
    7890|7891|7897|1080|1087|10808|10809|6152|6153) bump 0.8 "system proxy ${host:-PAC}:$port (typical Clash/V2Ray port)" ;;
    *) bump 0.5 "system proxy ${host:-PAC}${port:+:$port}" ;;
  esac
fi

envp=$(printf '%s\n' "${http_proxy:-}" "${https_proxy:-}" "${all_proxy:-}" "${HTTP_PROXY:-}" "${HTTPS_PROXY:-}" "${ALL_PROXY:-}" | grep -v '^$' | head -n 1)
rcp=$(cat "$HOME/.zshrc" "$HOME/.zprofile" "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.profile" 2>/dev/null \
      | grep -iE '^[[:space:]]*export[[:space:]]+(https?|all)_proxy=' | head -n 1)
if [ -n "$envp$rcp" ]; then
  h=$(printf '%s %s' "$envp" "$rcp" | grep -oE '://[^/"'"'"' ]+' | head -n 1 | sed 's#://##; s#.*@##')
  bump 0.5 "shell proxy ${h:-set}"
fi

gp=$(git config --global --get http.proxy 2>/dev/null || git config --global --get https.proxy 2>/dev/null)
[ -n "$gp" ] && bump 0.4 "git proxy $(printf '%s' "$gp" | sed 's#.*://##; s#.*@##')"

clients=$(ps -axco comm 2>/dev/null | grep -iE '^(clash|clashx|clash-verge|verge-mihomo|mihomo|v2ray|v2rayu|xray|sing-box|shadowsocks|ss-local|surge|stash|quantumult|trojan|hysteria|nekoray|flclash)' | sort -u | tr '\n' ',' | sed 's/,$//')
[ -n "$clients" ] && bump 0.7 "proxy client running: $clients"

echo "score=$s"
echo "detail=${notes:-No proxy detected}"
