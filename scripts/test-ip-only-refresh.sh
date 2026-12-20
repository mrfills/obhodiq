#!/bin/sh
set -eu
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
repo="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
export UCI_LOG="$d/uci-log" CURRENT="$d/current" SERVICE_LOG="$d/service-log"
sed 's@/etc/init.d/podkop @mock_reload @g; s@/usr/bin/obhodiq refresh-latency@true refresh-latency@g' "$repo/packages/obhodiq/files/usr/lib/obhodiq/subscription.sh" > "$d/test-sub.sh"
. "$d/test-sub.sh"
PARSED_FILE="$d/parsed"
PODKOP_APPLY_RESULT_FILE="$d/result"
PODKOP_APPLY_FILE="$d/apply"
PODKOP_UCI_SNIPPET_FILE="$d/snippet"
UCI_BIN="$d/uci"
cat > "$UCI_BIN" <<'UCI'
#!/bin/sh
case "$*" in
  *'get podkop.main.connection_type') echo proxy;;
  *'get podkop.main.proxy_config_type') echo urltest;;
  *'get podkop.main.proxy_string') :;;
  *'get podkop.main.urltest_proxy_links') cat "$CURRENT";;
  *) echo write >> "$UCI_LOG";;
esac
UCI
chmod +x "$UCI_BIN"
require_jq() { :; }
init_storage_files() { :; }
get_manager_enabled() { echo 1; }
write_podkop_apply_script() { echo '{"section_name":"main","enabled_count":1,"active_tag":"main-1-out"}'; }
config_get() { echo manual; }
has_uci() { :; }
has_podkop_service() { :; }
has_podkop_cmd() { :; }
mock_reload() { echo "$1" >> "$SERVICE_LOG"; }
podkop_exec() {
  case "$*" in
    'clash_api get_proxies') echo '{"proxies":{"main-out":{"now":"main-1-out"}}}';;
    *) echo '{"success":true}';;
  esac
}
log_msg() { :; }
old='vless://a@192.0.2.1:443?sid=old&sni=old.example'
same='vless://a@192.0.2.1:443?sid=new&sni=new.example'
other='vless://a@192.0.2.2:443?sid=new&sni=new.example'
port='vless://b@192.0.2.1:8443?sid=new&sni=new.example'
host1='vless://a@example.com:443?sid=one'
host2='vless://a@example.com:443?sid=two'
test_case() {
  rm -f "$UCI_LOG" "$SERVICE_LOG"
  printf '%s\n' "$2" > "$CURRENT"
  printf '%s\n' "$3" | jq -Rn '[inputs | select(length > 0) | {url:.}] | {servers:.}' > "$PARSED_FILE"
  apply_podkop_config "$1" >/dev/null
  reason=$(jq -r '.reason // empty' "$PODKOP_APPLY_RESULT_FILE")
  if [ "$4" = apply ]; then
    jq -e '.applied' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
    test -s "$UCI_LOG"
    test "$(cat "$SERVICE_LOG")" = reload
  else
    test "$reason" = "$4"
    test ! -e "$UCI_LOG"
    test ! -e "$SERVICE_LOG"
  fi
  printf 'OK %s\n' "$5"
}
test_case --skip-same-ip "$old" "$same" same_ip 'scheduled same IP, different sid/sni'
test_case --skip-same-ip "$old" "$other" apply 'scheduled new IP'
test_case --skip-same-ip "$old" "$port" same_ip 'scheduled same IP, different port and credentials'
test_case --skip-unchanged "$old" "$same" apply 'manual refresh applies new settings on the same IP'
test_case --skip-unchanged "$old" "$old" unchanged 'manual refresh avoids identical reapply'
test_case --skip-same-ip "$old" "" no_usable_links 'empty result protects working configuration'
test_case --skip-same-ip "$host1" "$host2" apply 'hostname falls back to original behavior'
test_case --skip-same-ip "$(printf '%s\n%s' "$old" "$other")" "$same" apply 'removed endpoint applies'
test_case --skip-same-ip "$(printf '%s\n%s' "$old" "$other")" "$(printf '%s\n%s' "$other" "$same")" apply 'reordered endpoint list applies'
test_case --skip-same-ip "$(printf '%s\n%s' "$old" "$host1")" "$(printf '%s\n%s' "$same" "$host2")" apply 'mixed list falls back'

# The short interval is optional; existing or invalid settings retain their mapping.
[ "$(normalize_update_schedule 3m)" = 3m ]
[ "$(update_schedule_to_cron 3m)" = '*/3 * * * *' ]
[ "$(update_schedule_to_cron 30m)" = '*/30 * * * *' ]
[ "$(update_schedule_to_cron invalid)" = '' ]
printf 'OK three-minute and existing schedule mappings\n'
