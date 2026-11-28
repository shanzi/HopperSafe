#!/bin/sh
# Public IP geolocation via ipinfo.io. Sends one HTTPS request (disabled by default).
json=$(curl -fsS --max-time 6 https://ipinfo.io/json 2>/dev/null)
if [ -z "$json" ]; then
  echo "error=Could not reach ipinfo.io"
  exit 0
fi
field() { printf '%s' "$json" | grep -o "\"$1\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" | head -n 1 | sed 's/.*:[[:space:]]*"//; s/"$//'; }
country=$(field country)
org=$(field org)
city=$(field city)
tz=$(field timezone)

s=0
case "$country" in
  CN) s=1.0 ;;
  HK|MO) s=0.6 ;;
  RU|IR|KP|BY|CU|SY) s=1.0 ;;
esac
# Datacenter / hosting ASNs often mean a VPN or relay exit.
if printf '%s' "$org" | grep -qiE 'amazon|aws|google cloud|digitalocean|vultr|choopa|linode|akamai|ovh|hetzner|oracle|microsoft|azure|alibaba|tencent|m247|datacamp|leaseweb|contabo|bandwagon|it7|dmit|racknerd|cloudflare'; then
  [ "$(echo "$s < 0.5" | bc)" = 1 ] && s=0.5
  dc=" (datacenter ASN)"
fi
# IP time zone vs. system time zone mismatch.
systz=$(readlink /etc/localtime 2>/dev/null | sed 's#.*/zoneinfo/##')
if [ -n "$tz" ] && [ -n "$systz" ] && [ "$tz" != "$systz" ]; then
  [ "$(echo "$s < 0.3" | bc)" = 1 ] && s=0.3
  mm="; IP tz $tz ≠ system $systz"
fi
echo "score=$s"
echo "detail=$country ${city:-} — ${org:-unknown}${dc:-}${mm:-}"
