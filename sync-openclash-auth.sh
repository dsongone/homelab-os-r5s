#!/bin/sh
CFG="/etc/openclash/$(basename "$(uci -q get openclash.config.config_path)")"
[ -f "$CFG" ] || CFG=$(ls /etc/openclash/config/*.yaml 2>/dev/null | head -1)
AUTH=$(awk '/^authentication:/{f=1;next} f&&/-/{gsub(/^[ \t-]+/,""); gsub(/"/,""); print; exit}' "$CFG")
[ -n "$AUTH" ] || { echo NO_AUTH_FOUND; exit 1; }
U=${AUTH%%:*}; P=${AUTH#*:}
[ -n "$U" ] && [ -n "$P" ] && [ "$U" != "$AUTH" ] || { echo AUTH_PARSE_FAIL; exit 1; }
touch /etc/config/nikki
uci set nikki.mixin='mixin'
uci set nikki.mixin.mixed_port='7890'
uci -q get nikki.@authentication[0] >/dev/null 2>&1 || uci add nikki authentication >/dev/null
uci set nikki.@authentication[0].username="$U"
uci set nikki.@authentication[0].password="$P"
uci commit nikki
echo UCI_SET_OK
CODE=$(curl -s -o /dev/null -w "%{http_code}" --max-time 10 -x "http://$U:$P@127.0.0.1:7890" http://cp.cloudflare.com/generate_204)
echo "PROXY_TEST_CODE=$CODE"
