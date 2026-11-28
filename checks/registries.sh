#!/bin/sh
# Package manager registries pointing at China mirrors (hostnames only).
mirror='npmmirror|taobao|tuna\.tsinghua|mirrors\.ustc|ustc\.edu|aliyun|tencentyun|cloud\.tencent|mirrors\.tencent|huaweicloud|douban|bfsu|sjtu|nju\.edu|\.edu\.cn|goproxy\.cn|goproxy\.io|rsproxy\.cn|mirrors\.163|cnpmjs'
hits=""
chk() { # $1 label, $2 text
  h=$(printf '%s' "$2" | grep -oiE "[a-z0-9.-]*($mirror)[a-z0-9.-]*" | head -n 1)
  [ -n "$h" ] && hits="${hits:+$hits, }$1→$h"
}

chk npm  "$(cat "$HOME/.npmrc" 2>/dev/null) ${npm_config_registry:-}"
command -v npm >/dev/null 2>&1 && chk npm-config "$(npm config get registry 2>/dev/null)"
chk yarn "$(cat "$HOME/.yarnrc" "$HOME/.yarnrc.yml" 2>/dev/null)"
chk pip  "$(cat "$HOME/.pip/pip.conf" "$HOME/.config/pip/pip.conf" "$HOME/Library/Application Support/pip/pip.conf" /etc/pip.conf 2>/dev/null) ${PIP_INDEX_URL:-}"
chk uv   "$(cat "$HOME/.config/uv/uv.toml" 2>/dev/null) ${UV_INDEX_URL:-}"
chk conda "$(cat "$HOME/.condarc" 2>/dev/null)"
chk cargo "$(cat "$HOME/.cargo/config.toml" "$HOME/.cargo/config" 2>/dev/null)"
command -v go >/dev/null 2>&1 && chk go "$(go env GOPROXY 2>/dev/null)"
rc=$(cat "$HOME/.zshrc" "$HOME/.zprofile" "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.profile" 2>/dev/null)
chk homebrew "$(printf '%s' "$rc" | grep -E 'HOMEBREW_(BOTTLE_DOMAIN|API_DOMAIN|BREW_GIT_REMOTE|CORE_GIT_REMOTE)') ${HOMEBREW_BOTTLE_DOMAIN:-} ${HOMEBREW_API_DOMAIN:-}"
chk env "$(printf '%s' "$rc" | grep -E 'GOPROXY|RUSTUP_DIST_SERVER|PIP_INDEX_URL|NPM_CONFIG_REGISTRY|npm_config_registry')"

n=$(printf '%s' "$hits" | awk -F', ' 'NF{print NF}')
case "${n:-0}" in
  0) s=0 ;;
  1) s=0.6 ;;
  *) s=1.0 ;;
esac
echo "score=$s"
echo "detail=${hits:-No China mirrors configured}"
