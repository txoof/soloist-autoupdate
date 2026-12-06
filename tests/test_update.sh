#!/bin/bash
# Tests for bin/soloist-update decision branches (fetch is replaced by a recorder).
# Run: bash tests/test_update.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=helpers/agent1_lib.sh
. "$HERE/helpers/agent1_lib.sh"
UPDATE="$REPO/bin/soloist-update"

# upd_env: new_env plus the fetch recorder
upd_env() {
  new_env
  export SOLOIST_FETCH_CMD="$REPO/tests/fakes/agent1_fetch"
  : > "$FAKE_FETCH_LOG"
}
fetched() { tr -d '\n' < "$FAKE_FETCH_LOG"; }

section "no binary"
upd_env
touch "$SOLOIST_DATA_DIR/expired"
run "$UPDATE"
assert_eq "exit 0" 0 "$RC"
assert_eq "fetch not called" "" "$(fetched)"
check "stale expired flag removed" test ! -e "$SOLOIST_DATA_DIR/expired"

section "no binary but config exists: fetch (install done while offline)"
upd_env
printf "DEVICE_NAME=Pi\nAPI_KEY=abc\n" > "$SOLOIST_CONF"
touch "$SOLOIST_DATA_DIR/expired"
run "$UPDATE"
assert_eq "exit 0" 0 "$RC"
assert_eq "fetch called" "fetch " "$(fetched)"
check "flag left for fetch to clear" test -f "$SOLOIST_DATA_DIR/expired"
upd_env
printf "DEVICE_NAME=Pi\nAPI_KEY=abc\n" > "$SOLOIST_CONF"
export FAKE_FETCH_EXIT=3
run "$UPDATE"
assert_eq "fetch failure passed on (timer retries)" 3 "$RC"

section "fresh build"
upd_env
install_existing 5 10
run "$UPDATE"
assert_eq "exit 0" 0 "$RC"
assert_eq "no fetch" "" "$(fetched)"
check "says fresh" grep -q 'Still fresh' "$T/out"

section "parsed: 59 days no, 60 days yes"
upd_env
install_existing 5 59
run "$UPDATE"
assert_eq "59 days: no fetch" "" "$(fetched)"
upd_env
install_existing 5 60
run "$UPDATE"
assert_eq "60 days: fetch" "fetch " "$(fetched)"
upd_env
install_existing 5 75
run "$UPDATE"
assert_eq "75 days: fetch" "fetch " "$(fetched)"

section "fallback source: 29 days no, 30 days yes"
upd_env
install_existing 5 29 fallback
run "$UPDATE"
assert_eq "29 days: no fetch" "" "$(fetched)"
upd_env
install_existing 5 30 fallback
run "$UPDATE"
assert_eq "30 days: fetch" "fetch " "$(fetched)"

section "unknown source treated like fallback"
upd_env
install_existing 5 31 weird
run "$UPDATE"
assert_eq "31 days, unknown source: fetch" "fetch " "$(fetched)"
upd_env
install_existing 5 20 weird
run "$UPDATE"
assert_eq "20 days, unknown source: no fetch" "" "$(fetched)"

section "expired flag"
upd_env
install_existing 5 10
touch "$SOLOIST_DATA_DIR/expired"
run "$UPDATE"
assert_eq "fetch --restart-now" "fetch --restart-now" "$(fetched)"
check "flag left for fetch to clear" test -f "$SOLOIST_DATA_DIR/expired"

section "expired flag wins over pending"
upd_env
install_existing 5 10
touch "$SOLOIST_DATA_DIR/expired" "$SOLOIST_DATA_DIR/restart-pending"
run "$UPDATE"
assert_eq "fetch --restart-now" "fetch --restart-now" "$(fetched)"

section "restart pending"
upd_env
install_existing 5 10
touch "$SOLOIST_DATA_DIR/restart-pending"
run "$UPDATE"
assert_eq "fetch --apply-pending" "fetch --apply-pending" "$(fetched)"

section "version.json problems"
upd_env
install_existing 5 10
rm "$SOLOIST_DATA_DIR/version.json"
run "$UPDATE"
assert_eq "missing version.json: fetch" "fetch " "$(fetched)"
upd_env
install_existing 5 10
echo 'not json at all' > "$SOLOIST_DATA_DIR/version.json"
run "$UPDATE"
assert_eq "garbage version.json: fetch" "fetch " "$(fetched)"
upd_env
install_existing 5 10
write_version_json "$SOLOIST_DATA_DIR/version.json" x "not-a-date" parsed
run "$UPDATE"
assert_eq "unparseable date: fetch" "fetch " "$(fetched)"
upd_env
install_existing 5 10
write_version_json "$SOLOIST_DATA_DIR/version.json" x "$(date -u -d '10 days' +%Y-%m-%d)" parsed
run "$UPDATE"
assert_eq "future date: fetch" "fetch " "$(fetched)"

section "exit status of fetch is passed on"
upd_env
install_existing 5 70
export FAKE_FETCH_EXIT=6
run "$UPDATE"
assert_eq "fetch exit 6 -> update exit 6" 6 "$RC"

section "default fetch is the sibling script"
upd_env
unset SOLOIST_FETCH_CMD
install_existing 5 10
touch "$SOLOIST_DATA_DIR/restart-pending"
# no pending-relevant service state: sibling soloist-fetch runs for real against temp dirs
run "$UPDATE"
assert_eq "sibling soloist-fetch ran (nothing to apply: exit 0)" 0 "$RC"

finish
