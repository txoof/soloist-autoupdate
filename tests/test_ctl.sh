#!/usr/bin/env bash
# Tests for bin/soloist-ctl. Uses fakes first in PATH; never touches the real system.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0 runs=0
ok() { runs=$((runs + 1)); }
fail() { runs=$((runs + 1)); fails=$((fails + 1)); echo "FAIL: $*"; }
contains() { case $1 in *"$2"*) ok ;; *) fail "$3: expected '$2' in: $1" ;; esac; }
lacks() { case $1 in *"$2"*) fail "$3: found '$2' in: $1" ;; *) ok ;; esac; }
# shellcheck disable=SC2015  # fail only runs when check fails; ok cannot fail
eq() { [ "$1" = "$2" ] && ok || fail "$3: expected '$2' got '$1'"; }

# Layout: copy soloist-ctl next to a lib dir (real common.sh if present, else a stub, only in $T).
mkdir -p "$T/pi/bin" "$T/pi/lib" "$T/fakebin" "$T/bindir" "$T/data" "$T/cache"
cp "$ROOT/bin/soloist-ctl" "$T/pi/bin/"
if [ -f "$ROOT/lib/soloist-common.sh" ]; then
  cp "$ROOT/lib/soloist-common.sh" "$T/pi/lib/"
else
  cat > "$T/pi/lib/soloist-common.sh" <<'STUB'
conf_get() { sed -n "s/^$1='\\(.*\\)'\$/\\1/p" "$SOLOIST_CONF" | tail -n 1; }
build_date_from_version() { printf '%s' "$1" | sed -n 's/.*(\([0-9]\{4\}\)\([0-9][0-9]\)\([0-9][0-9]\)).*/\1-\2-\3/p' | head -n 1; }
days_since() { echo $(( ($(date +%s) - $(date -d "$1" +%s)) / 86400 )); }
STUB
fi
CTL="$T/pi/bin/soloist-ctl"

cat > "$T/fakebin/systemctl" <<FAKE
#!/bin/sh
echo "systemctl \$*" >> "$T/calls"
case "\$*" in *is-active*) echo active ;; esac
exit 0
FAKE
cat > "$T/fakebin/journalctl" <<FAKE
#!/bin/sh
echo "journalctl \$*" >> "$T/calls"
FAKE
cat > "$T/pi/bin/soloist-fetch" <<FAKE
#!/bin/sh
echo "fetch \$*" >> "$T/calls"
exit 0
FAKE
cat > "$T/np" <<'FAKE'
#!/bin/sh
echo '{"status":"paused","track":"Fake"}'
FAKE
cat > "$T/bindir/soloist" <<FAKE
#!/bin/sh
case "\$1" in
  --version) echo "soloist 1.3.7.382 build 1787148122 (20260819) (gb24005ef4) (linux/aarch64)" ;;
  *) echo "soloist \$*" >> "$T/calls"; echo "pairing output" ;;
esac
FAKE
chmod +x "$T"/fakebin/* "$T/pi/bin/soloist-fetch" "$T/np" "$T/bindir/soloist"
printf "DEVICE_NAME='Living Room'\nAPI_KEY='SECRETKEY123'\n" > "$T/soloist.conf"
chmod 600 "$T/soloist.conf"

run() { # run args...; sets out, rc, calls
  : > "$T/calls"
  out=$(env PATH="$T/fakebin:$PATH" SOLOIST_CONF="$T/soloist.conf" SOLOIST_BIN_DIR="$T/bindir" \
    SOLOIST_DATA_DIR="$T/data" SOLOIST_CACHE_DIR="$T/cache" SOLOIST_NOWPLAYING_CMD="$T/np" \
    HOME="$T/home" "$CTL" "$@" 2>&1)
  rc=$?
  calls=$(cat "$T/calls")
}

run help; eq "$rc" 0 "help rc"; contains "$out" "usage: soloist-ctl" "help text"
run; eq "$rc" 0 "no args rc"; contains "$out" "usage:" "no args shows usage"
run frobnicate; eq "$rc" 2 "unknown rc"; contains "$out" "usage:" "unknown shows usage"

run version; eq "$rc" 0 "version rc"; contains "$out" "soloist 1.3.7.382" "version output"

touch "$T/data/restart-pending"
run status; eq "$rc" 0 "status rc"
contains "$out" "service:     active" "status service"
contains "$out" "1.3.7.382" "status version"
contains "$out" "2026-08-19" "status build date"
contains "$out" "restart-pending" "status flag"
contains "$out" '"track":"Fake"' "status now playing"
lacks "$out" "SECRETKEY123" "status leaks key"
rm "$T/data/restart-pending"

run update --force; eq "$rc" 0 "update rc"; eq "$calls" "fetch --force" "update passes --force"
run update; eq "$calls" "fetch " "update no args"
run update --bogus; eq "$rc" 2 "update bad option rc"; eq "$calls" "" "update bad option does not fetch"

run restart; eq "$rc" 0 "restart rc"; contains "$calls" "systemctl --user restart soloist" "restart call"

run logs; contains "$calls" "journalctl --user -u soloist -f" "logs call"

run pair; eq "$rc" 0 "pair rc"
lacks "$out" "SECRETKEY123" "pair output must not show key"
contains "$out" "pairing output" "pair shows soloist output"
stop_line=$(grep -n 'systemctl --user stop soloist' "$T/calls" | head -n1 | cut -d: -f1)
pair_line=$(grep -n '^soloist ' "$T/calls" | head -n1 | cut -d: -f1)
start_line=$(grep -n 'systemctl --user start soloist' "$T/calls" | head -n1 | cut -d: -f1)
if [ -n "$stop_line" ] && [ -n "$pair_line" ] && [ -n "$start_line" ] && [ "$stop_line" -lt "$pair_line" ] && [ "$pair_line" -lt "$start_line" ]; then ok; else fail "pair order stop/pair/start: $calls"; fi
contains "$calls" "-k SECRETKEY123" "pair passes key as argument"
contains "$calls" "-n Living Room" "pair passes name"
contains "$calls" " -p" "pair passes -p"

printf "DEVICE_NAME='x'\n" > "$T/soloist.conf"
run pair; eq "$rc" 1 "pair without key fails"; lacks "$calls" "systemctl --user stop" "pair without key must not stop service"

echo "test_ctl.sh: $((runs - fails))/$runs checks passed"
[ "$fails" -eq 0 ]
