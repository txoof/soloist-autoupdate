#!/bin/bash
# Tests for bin/start-soloist and conf_get.
# Run: bash tests/test_start.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=helpers/agent1_lib.sh
. "$HERE/helpers/agent1_lib.sh"
START="$REPO/bin/start-soloist"
ARGS_OUT=""

start_env() {
  new_env
  export FAKE_SOLOIST_OUT="$T/args"
  ARGS_OUT="$T/args"
  write_fake_soloist "$SOLOIST_BIN_DIR/soloist" "$(ver_line 1 1)"
}
args_line() { tr '\n' '|' < "$ARGS_OUT"; }

section "full config -> correct arguments"
start_env
cat > "$SOLOIST_CONF" <<'CONF'
# comment
DEVICE_NAME='Living Room'
API_KEY='s3cr3t-key-XYZ'
INITIAL_VOLUME=35
PIPEWIRE_DEVICE=alsa_output.test
WS_ADDR=127.0.0.1:9999
CACHE_MB=250
CONF
run "$START"
assert_eq "exit 0" 0 "$RC"
assert_eq "arguments" "-n|Living Room|-k|s3cr3t-key-XYZ|-D|$T/data|-C|$T/cache|-z|250|-w|127.0.0.1:9999|-i|35|-d|alsa_output.test|" "$(args_line)"
check "key not printed by start-soloist" bash -c "! grep -q 's3cr3t' '$T/out'"

section "defaults: no -i / -d, WS and cache defaults"
start_env
printf "DEVICE_NAME=Pi\nAPI_KEY=abc\nINITIAL_VOLUME=\nPIPEWIRE_DEVICE=\n" > "$SOLOIST_CONF"
run "$START"
assert_eq "arguments" "-n|Pi|-k|abc|-D|$T/data|-C|$T/cache|-z|500|-w|127.0.0.1:9878|" "$(args_line)"

section "quote escaping and odd characters in values"
start_env
printf "DEVICE_NAME='Bob'\\\\''s Pi'\nAPI_KEY='a b\$c\`d#e'\n" > "$SOLOIST_CONF"
run "$START"
assert_eq "arguments" "-n|Bob's Pi|-k|a b\$c\`d#e|-D|$T/data|-C|$T/cache|-z|500|-w|127.0.0.1:9878|" "$(args_line)"

section "bad numbers are ignored"
start_env
printf "DEVICE_NAME=Pi\nAPI_KEY=abc\nINITIAL_VOLUME=loud\nCACHE_MB=lots\n" > "$SOLOIST_CONF"
run "$START"
assert_eq "arguments" "-n|Pi|-k|abc|-D|$T/data|-C|$T/cache|-z|500|-w|127.0.0.1:9878|" "$(args_line)"

section "config is never sourced"
start_env
printf "DEVICE_NAME=Pi\nAPI_KEY=abc\ntouch %s/pwned\nCACHE_MB=\$(touch %s/pwned2)\n" "$T" "$T" > "$SOLOIST_CONF"
run "$START"
check "no code ran" bash -c "test ! -e '$T/pwned' && test ! -e '$T/pwned2'"

section "unconfigured -> exit 0, soloist not started"
start_env
printf "DEVICE_NAME=Pi\nAPI_KEY=\n" > "$SOLOIST_CONF"
run "$START"
assert_eq "empty key: exit 0" 0 "$RC"
check "soloist not run" test ! -e "$ARGS_OUT"
start_env
printf "API_KEY=abc\n" > "$SOLOIST_CONF"
run "$START"
assert_eq "no name: exit 0" 0 "$RC"
check "soloist not run" test ! -e "$ARGS_OUT"
start_env
rm -f "$SOLOIST_CONF"
run "$START"
assert_eq "no config file: exit 0" 0 "$RC"
check "soloist not run" test ! -e "$ARGS_OUT"

section "binary missing -> exit 0"
start_env
rm -f "$SOLOIST_BIN_DIR/soloist"
printf "DEVICE_NAME=Pi\nAPI_KEY=abc\n" > "$SOLOIST_CONF"
run "$START"
assert_eq "exit 0" 0 "$RC"
check "says not installed" grep -q 'not installed' "$T/out"

section "exit codes pass through; 10 writes the flag"
start_env
printf "DEVICE_NAME=Pi\nAPI_KEY=abc\n" > "$SOLOIST_CONF"
FAKE_SOLOIST_EXIT=3 run "$START"
assert_eq "exit 3 passes through" 3 "$RC"
check "no flag for exit 3" test ! -e "$SOLOIST_DATA_DIR/expired"
FAKE_SOLOIST_EXIT=1 run "$START"
assert_eq "exit 1 passes through" 1 "$RC"
FAKE_SOLOIST_EXIT=10 run "$START"
assert_eq "exit 10 passes through" 10 "$RC"
check "expired flag written" test -f "$SOLOIST_DATA_DIR/expired"
touch -d '2001-01-01 00:00:00' "$SOLOIST_DATA_DIR/expired"
FAKE_SOLOIST_EXIT=10 run "$START"
assert_eq "exit 10 again" 10 "$RC"
assert_eq "flag not re-touched" "$(date -d '2001-01-01 00:00:00' +%s)" "$(stat -c %Y "$SOLOIST_DATA_DIR/expired")"

section "SIGTERM is forwarded to soloist, exit code propagated"
start_env
printf "DEVICE_NAME=Pi\nAPI_KEY=abc\n" > "$SOLOIST_CONF"
export FAKE_SOLOIST_SLEEP=1 FAKE_SOLOIST_TERM_EXIT=7
bash "$START" > "$T/out" 2>&1 &
PID=$!
for _ in $(seq 1 100); do [ -e "$ARGS_OUT.started" ] && break; sleep 0.1; done
check "soloist started" test -e "$ARGS_OUT.started"
kill -TERM "$PID"
wait "$PID"; RC=$?
check "soloist got SIGTERM" test -e "$ARGS_OUT.term"
assert_eq "exit code of soloist propagated" 7 "$RC"
unset FAKE_SOLOIST_SLEEP FAKE_SOLOIST_TERM_EXIT

section "validation: WS_ADDR, CACHE_MB, INITIAL_VOLUME"

vstart() { # vstart "conf lines" ; runs start-soloist
  start_env
  printf "DEVICE_NAME=Pi\nAPI_KEY=abc\n%s\n" "$1" > "$SOLOIST_CONF"
  run "$START"
}
vstart "WS_ADDR=0.0.0.0:9878"
assert_eq "public WS_ADDR replaced" "-n|Pi|-k|abc|-D|$T/data|-C|$T/cache|-z|500|-w|127.0.0.1:9878|" "$(args_line)"
check "WS_ADDR warning" grep -q 'WARNING: WS_ADDR' "$T/out"
vstart "WS_ADDR=192.168.1.5:9878"
check "LAN address replaced" bash -c "grep -q -- '-w' '$ARGS_OUT' && tail -n 1 '$ARGS_OUT' | grep -qx '127.0.0.1:9878'"
vstart "WS_ADDR=9878"
check "no host/port replaced" grep -q 'WARNING: WS_ADDR' "$T/out"
for a in 127.0.0.1:9000 localhost:9000 "[::1]:9000"; do
  vstart "WS_ADDR=$a"
  assert_eq "WS_ADDR $a kept" "-n|Pi|-k|abc|-D|$T/data|-C|$T/cache|-z|500|-w|$a|" "$(args_line)"
done
vstart "CACHE_MB=50"
assert_eq "CACHE_MB 50 -> 500" "-n|Pi|-k|abc|-D|$T/data|-C|$T/cache|-z|500|-w|127.0.0.1:9878|" "$(args_line)"
check "CACHE_MB warning" grep -q 'WARNING: CACHE_MB' "$T/out"
vstart "CACHE_MB=99"
check "99 -> 500" grep -qx 500 "$ARGS_OUT"
vstart "CACHE_MB=100"
check "100 kept" grep -qx 100 "$ARGS_OUT"
vstart "CACHE_MB=0"
check "0 kept (no cache)" grep -qx 0 "$ARGS_OUT"
assert_eq "0: no warning" 0 "$(grep -c 'WARNING: CACHE_MB' "$T/out")"
vstart "INITIAL_VOLUME=101"
assert_eq "volume 101 omitted" "-n|Pi|-k|abc|-D|$T/data|-C|$T/cache|-z|500|-w|127.0.0.1:9878|" "$(args_line)"
check "volume warning" grep -q 'WARNING: INITIAL_VOLUME' "$T/out"
vstart "INITIAL_VOLUME=-5"
check "negative omitted" bash -c "! grep -qx -- '-i' '$ARGS_OUT'"
vstart "INITIAL_VOLUME=3.5"
check "decimal omitted" bash -c "! grep -qx -- '-i' '$ARGS_OUT'"
vstart "INITIAL_VOLUME=0"
assert_eq "volume 0 kept" "-n|Pi|-k|abc|-D|$T/data|-C|$T/cache|-z|500|-w|127.0.0.1:9878|-i|0|" "$(args_line)"
vstart "INITIAL_VOLUME=100"
check "volume 100 kept" grep -qx 100 "$ARGS_OUT"
vstart "INITIAL_VOLUME=050"
check "leading zeros normalised" grep -qx 50 "$ARGS_OUT"

section "start removes restart-pending"
start_env
printf "DEVICE_NAME=Pi\nAPI_KEY=abc\n" > "$SOLOIST_CONF"
touch "$SOLOIST_DATA_DIR/restart-pending"
run "$START"
assert_eq "exit 0" 0 "$RC"
check "restart-pending removed" test ! -e "$SOLOIST_DATA_DIR/restart-pending"
start_env
touch "$SOLOIST_DATA_DIR/restart-pending"
run "$START"
check "kept when not configured (soloist did not start)" test -e "$SOLOIST_DATA_DIR/restart-pending"

section "conf_get and python read_conf agree on tricky.conf"
new_env
# shellcheck source=../lib/soloist-common.sh
. "$REPO/lib/soloist-common.sh"
SOLOIST_CONF="$REPO/tests/fixtures/tricky.conf"
n=0
while IFS=$'\t' read -r key want; do
  [ -n "$key" ] || continue
  n=$((n + 1))
  assert_eq "conf_get $key" "$want" "$(conf_get "$key")"
  py=$(python3 -I -c '
import sys
sys.path.insert(0, sys.argv[1])
import soloist_ws as ws
sys.stdout.write(ws.read_conf(sys.argv[2], sys.argv[3], ""))' "$REPO/lib" "$SOLOIST_CONF" "$key")
  assert_eq "python read_conf $key == conf_get" "$(conf_get "$key")" "$py"
done < "$REPO/tests/fixtures/tricky.expected"
assert_eq "all fixture rows ran" 1 "$([ "$n" -gt 15 ] && echo 1 || echo 0)"

section "conf_get parser"
new_env
# shellcheck source=../lib/soloist-common.sh
. "$REPO/lib/soloist-common.sh"
# shellcheck disable=SC1003  # quoting is test data
printf '# c\n\n  SPACED = x\nA=1\nA=2\nQ='"'"'it'"'"'\\'"'"''"'"'s'"'"'\nCR=val\r\nTRAIL=  padded  \nEMPTY=\nEQ=a=b\nHASH=a#b\nNOTA=zzz\n' > "$SOLOIST_CONF"
assert_eq "last assignment wins" 2 "$(conf_get A)"
assert_eq "quote escape" "it's" "$(conf_get Q)"
assert_eq "CRLF stripped" val "$(conf_get CR)"
assert_eq "unquoted value trimmed" padded "$(conf_get TRAIL)"
assert_eq "empty -> default" dflt "$(conf_get EMPTY dflt)"
assert_eq "missing -> default" dflt "$(conf_get NOPE dflt)"
assert_eq "missing, no default" "" "$(conf_get NOPE)"
assert_eq "= inside value" "a=b" "$(conf_get EQ)"
assert_eq "# inside value is literal" "a#b" "$(conf_get HASH)"
assert_eq "key must match exactly" "" "$(conf_get NOT)"
assert_eq "key with spaces around = is not accepted" "" "$(conf_get SPACED)"
printf "T='trailing space '\n" > "$SOLOIST_CONF"
assert_eq "spaces inside quotes kept" "trailing space " "$(conf_get T)"
SOLOIST_CONF="$T/nonexistent"
assert_eq "no file" dflt "$(conf_get A dflt)"

finish
