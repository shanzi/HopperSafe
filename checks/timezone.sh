#!/bin/sh
# Time zone of the machine (and TZ override). Output: score=<0..1>, detail=<text>
tz="${TZ:-}"
if [ -z "$tz" ]; then
  tz=$(readlink /etc/localtime 2>/dev/null | sed 's#.*/zoneinfo/##')
fi
[ -z "$tz" ] && tz="unknown"
off=$(date +%z)

case "$tz" in
  Asia/Shanghai|Asia/Chongqing|Asia/Chungking|Asia/Harbin|Asia/Urumqi|Asia/Kashgar|PRC|China/*)
    s=1.0 ;;
  Asia/Hong_Kong|Hongkong|Asia/Macau|Asia/Macao)
    s=0.6 ;;
  *)
    if [ "$off" = "+0800" ]; then s=0.3; else s=0; fi ;;
esac

echo "score=$s"
echo "detail=$tz (UTC$off)"
