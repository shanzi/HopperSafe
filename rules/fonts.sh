#!/bin/sh
# Chinese fonts that are registered system-wide (what browsers and other apps can see).
# Asks AppKit for the active font families and their files, so it finds fonts wherever they
# were installed (Font Book, ~/Library/Fonts, /Library/Fonts, font managers, macOS downloads).
#
#   Windows Chinese fonts (Microsoft YaHei, SimSun, SimHei, DengXian, ...)  1.0
#   Simplified-Chinese third-party fonts (Source Han SC, LXGW, FZ, ...)     0.6, 3+ families 1.0
#   Pan-CJK fonts (Noto Sans CJK, Source Han Sans)                           0.3
#   macOS on-demand Chinese fonts that were downloaded (Kaiti SC, ...)       0.3
# Fonts bundled privately inside Microsoft Office are mentioned but not scored:
# every Office for Mac install has them and other apps cannot use them.

out=$(osascript -l JavaScript 2>/dev/null <<'JXA'
ObjC.import("AppKit"); ObjC.import("CoreText");
const fm = $.NSFontManager.sharedFontManager;
const fams = ObjC.deepUnwrap(fm.availableFontFamilies) || [];
function pathOf(fam) {
  const m = ObjC.deepUnwrap(fm.availableMembersOfFontFamily(fam));
  if (!m || !m.length) return "";
  const f = $.NSFont.fontWithNameSize(m[0][0], 12);
  if (f.isNil()) return "";
  const u = $.CTFontCopyAttribute(f, $.kCTFontURLAttribute);
  return u ? ObjC.unwrap($(u).path) : "";
}
// Case-sensitive on purpose: the Apple font "Kaiti SC" must not match Windows "KaiTi".
const win = /^(Microsoft YaHei|SimSun|NSimSun|SimHei|KaiTi|FangSong|DengXian|YouYuan|LiSu|STXihei|STZhongsong|STXinwei|STCaiyun|STHupo|STLiti|STXingkai)( |$)/;
const sc = /(Source Han (Sans|Serif) (SC|CN)|Noto (Sans|Serif) SC\b|LXGW|Alibaba ?PuHuiTi|HarmonyOS Sans SC|Sarasa|^FZ|方正|ZCOOL|站酷|Smiley Sans|得意黑|OPPOSans|MiSans|Huiwen|汇文|霞鹜|思源.*(简|SC))/i;
const pan = /(Noto (Sans|Serif) CJK|^Source Han (Sans|Serif)$|^思源)/i;
const appleSC = /( SC$|^SimSong$|^Lantinghei)/;
const hit = { win: [], sc: [], pan: [], apple: [] };
for (const fam of fams) {
  if (!/[^\x00-\x7F]|YaHei|Sim|Kai|Fang|Deng|You|LiSu|^ST|Han|Noto|LXGW|PuHui|HarmonyOS|Sarasa|^FZ|ZCOOL|Smiley|OPPO|MiSans|Huiwen| SC$|Lantinghei/i.test(fam)) continue;
  const p = pathOf(fam);
  if (p.startsWith("/System/Library/Fonts/") || /^PingFang/.test(fam)) continue;   // ships with macOS
  if (win.test(fam)) hit.win.push(fam);
  else if (sc.test(fam)) hit.sc.push(fam);
  else if (pan.test(fam)) hit.pan.push(fam);
  else if (appleSC.test(fam) && p.includes("/AssetsV2/")) hit.apple.push(fam);
}
let s = 0;
if (hit.win.length) s = 1.0;
else if (hit.sc.length >= 3) s = 1.0;
else if (hit.sc.length) s = 0.6;
else if (hit.pan.length || hit.apple.length) s = 0.3;
function list(a) { return a.length <= 3 ? a.join(", ") : a.slice(0, 3).join(", ") + " +" + (a.length - 3) + " more"; }
const parts = [];
if (hit.win.length) parts.push("Windows Chinese fonts: " + list(hit.win));
if (hit.sc.length) parts.push("Simplified Chinese fonts: " + list(hit.sc));
if (hit.pan.length) parts.push("pan-CJK: " + list(hit.pan));
if (hit.apple.length) parts.push("downloaded macOS fonts: " + list(hit.apple));
"score=" + s + "\ndetail=" + (parts.join("; ") || "No extra Chinese fonts registered");
JXA
)

if [ -z "$out" ]; then
  # Fallback without AppKit: look at font file names in the user/local font folders.
  n=$(ls "$HOME/Library/Fonts" /Library/Fonts 2>/dev/null \
      | grep -ciE 'msyh|yahei|simsun|simhei|simkai|simfang|deng|sourcehan|notosans(cjk|sc)|lxgw|puhui|harmonyos|sarasa|^fz')
  case "$n" in 0) s=0 ;; 1|2) s=0.5 ;; *) s=1.0 ;; esac
  out="score=$s
detail=$n Chinese font file(s) in font folders (AppKit lookup unavailable)"
fi
echo "$out"

office=$(ls /Applications/Microsoft*.app/Contents/Resources/DFonts/msyh.ttc 2>/dev/null | head -n 1)
[ -n "$office" ] && echo "detail=Microsoft YaHei/SimSun bundled inside Microsoft Office (app-private, not scored)"
exit 0
