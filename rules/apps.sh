#!/bin/sh
# Installed China-market apps. Weak signal.
apps=$(ls /Applications "$HOME/Applications" 2>/dev/null)
found=""
for a in "WeChat" "QQ" "DingTalk" "钉钉" "Lark" "Feishu" "飞书" "企业微信" "WeCom" "WeWork" "TencentMeeting" "腾讯会议" "BaiduNetdisk" "百度网盘" "NeteaseMusic" "网易云音乐" "QQMusic" "Alipay" "Sogou" "Kuaishou" "Douyin" "抖音" "Xunlei" "迅雷"; do
  printf '%s\n' "$apps" | grep -qi "^$a" && found="${found:+$found, }$a"
done
n=$(printf '%s' "$found" | awk -F', ' 'NF{print NF}')
case "${n:-0}" in
  0) s=0 ;;
  1|2) s=0.5 ;;
  *) s=1.0 ;;
esac
echo "score=$s"
echo "detail=${found:-None found}"
