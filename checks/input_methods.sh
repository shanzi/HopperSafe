#!/bin/sh
# Enabled Chinese input sources and installed third-party Chinese IMEs.
src=$(defaults read com.apple.HIToolbox AppleEnabledInputSources 2>/dev/null)
s=0
found=""

if printf '%s' "$src" | grep -qiE 'SCIM|sogou|baidu|wetype|qqinput|iflytek|com\.tencent\.inputmethod'; then
  s=1.0; found="Simplified Chinese IME enabled"
elif printf '%s' "$src" | grep -qiE 'TCIM|Zhuyin|Cangjie'; then
  s=0.5; found="Traditional Chinese IME enabled"
fi

third=$(ls "/Library/Input Methods" "$HOME/Library/Input Methods" 2>/dev/null \
        | grep -iE 'sogou|搜狗|baidu|百度|wetype|微信输入法|qq|iflytek|讯飞' | head -n 3 | tr '\n' ',' | sed 's/,$//')
if [ -n "$third" ]; then
  [ "$s" = 0 ] && s=0.7
  found="${found:+$found; }installed: $third"
fi

echo "score=$s"
echo "detail=${found:-No Chinese input methods}"
