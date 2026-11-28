#!/bin/sh
# User-installed Simplified Chinese fonts. (PingFang ships with macOS, so it is ignored.)
pat='msyh|yahei|simsun|nsimsun|simhei|simkai|simfang|fangsong|kaiti|sourcehansans|sourcehanserif|notosanscjksc|notosanssc|notoserifsc|lxgw|alibabapuhui|harmonyos|sarasa|zcool|方正|微软雅黑|宋体|黑体|楷体|思源|霞鹜'
found=$(ls "$HOME/Library/Fonts" "/Library/Fonts" 2>/dev/null | grep -iE "$pat")
found=$(printf '%s\n' "$found" | grep -v '^$' | sort -u)
n=$(printf '%s\n' "$found" | grep -c . )
case "$n" in
  0) s=0 ;;
  1|2) s=0.5 ;;
  *) s=1.0 ;;
esac
sample=$(printf '%s\n' "$found" | head -n 3 | tr '\n' ',' | sed 's/,$//')
echo "score=$s"
if [ "$n" -gt 0 ]; then echo "detail=$n font(s): $sample"; else echo "detail=No extra Chinese fonts"; fi
