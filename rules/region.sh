#!/bin/sh
# macOS region (AppleLocale), e.g. en_US, zh_CN, en_CN.
loc=$(defaults read -g AppleLocale 2>/dev/null)
s=0
case "$loc" in
  *_CN|*_CN@*) s=1.0 ;;
  *_HK|*_HK@*|*_MO|*_MO@*) s=0.5 ;;
  zh_*) s=0.4 ;;
esac
echo "score=$s"
echo "detail=Region ${loc:-unknown}"
