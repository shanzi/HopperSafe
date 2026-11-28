#!/bin/sh
# Configured DNS resolvers vs. well-known China public resolvers.
servers=$( (scutil --dns 2>/dev/null | awk '/nameserver\[[0-9]+\]/ {print $3}'; \
            awk '/^nameserver/ {print $2}' /etc/resolv.conf 2>/dev/null) | sort -u)
cn_list="114.114.114.114 114.114.115.115 223.5.5.5 223.6.6.6 119.29.29.29 182.254.116.116 180.76.76.76 1.2.4.8 210.2.4.8 117.50.10.10 52.80.52.52 101.226.4.6 218.30.118.6 123.125.81.6 140.207.198.6 2400:3200::1 2400:3200:baba::1 2402:4e00:: 240c::6666 240c::6644"
s=0
hits=""
for ip in $servers; do
  for c in $cn_list; do
    [ "$ip" = "$c" ] && hits="${hits:+$hits, }$ip"
  done
  case "$ip" in
    198.18.*) [ "$s" = 0 ] && s=0.5; fake="fake-IP DNS $ip (proxy client)" ;;
  esac
done
[ -n "$hits" ] && s=1.0

list=$(printf '%s' "$servers" | tr '\n' ',' | sed 's/,$//')
if [ -n "$hits" ]; then detail="China DNS: $hits"
elif [ -n "${fake:-}" ]; then detail="$fake"
else detail="Resolvers: ${list:-none}"; fi
echo "score=$s"
echo "detail=$detail"
