#!/bin/sh
# Preferred UI languages and shell locale.
langs=$(defaults read -g AppleLanguages 2>/dev/null | tr -d ' "(),' | grep -v '^$')
first=$(printf '%s\n' "$langs" | head -n 1)
s=0

case "$first" in
  zh-Hans*|zh-CN*|zh_CN*) s=1.0 ;;
  zh-Hant*|zh-TW*|zh-HK*) s=0.5 ;;
  *)
    pos=0
    for l in $langs; do
      pos=$((pos + 1))
      case "$l" in
        zh-Hans*|zh-CN*)
          if [ $pos -eq 2 ]; then s=0.5; else s=0.3; fi
          break ;;
        zh*) s=0.2; break ;;
      esac
    done ;;
esac

# Shell locale (LANG / LC_ALL) from the login environment and rc files.
shell_lang=$(printf '%s %s %s' "${LANG:-}" "${LC_ALL:-}" "${LANGUAGE:-}")
rc=$(cat "$HOME/.zshrc" "$HOME/.zprofile" "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.profile" 2>/dev/null \
     | grep -E '^[[:space:]]*export[[:space:]]+(LANG|LC_ALL|LANGUAGE)=' | grep -o 'zh_CN[^"'"'"' ]*' | head -n 1)
case "$shell_lang $rc" in
  *zh_CN*) [ "$(echo "$s < 0.8" | bc)" = 1 ] && s=0.8; shell_note=", shell locale zh_CN" ;;
esac

list=$(printf '%s' "$langs" | tr '\n' ',' | sed 's/,$//')
echo "score=$s"
echo "detail=${list:-unknown}${shell_note:-}"
