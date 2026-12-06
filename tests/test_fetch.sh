#!/bin/bash
# Tests for bin/soloist-fetch and the helpers in lib/soloist-common.sh.
# Run: bash tests/test_fetch.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=helpers/agent1_lib.sh
. "$HERE/helpers/agent1_lib.sh"
FETCH="$REPO/bin/soloist-fetch"

section "fresh install"
new_env
echo expired > "$SOLOIST_DATA_DIR/expired"
make_archive "$(ver_line 5 5)"
run "$FETCH"
assert_eq "exit 0" 0 "$RC"
assert_eq "binary installed" "$(ver_line 5 5)" "$(installed_version)"
check "build_date parsed" grep -q "\"build_date\": \"$(date_ago_iso 5)\"" "$SOLOIST_DATA_DIR/version.json"
check "source is parsed" grep -q '"build_date_source": "parsed"' "$SOLOIST_DATA_DIR/version.json"
check "no prev on first install" test ! -e "$SOLOIST_BIN_DIR/soloist.prev"
check "expired flag cleared on success" test ! -e "$SOLOIST_DATA_DIR/expired"
assert_eq "service not enabled/active: no restart" 0 "$(restarts)"
check "no staging leftovers" bash -c "ls '$SOLOIST_BIN_DIR' | grep -qv 'soloist.new' "

section "fresh install, service enabled (failed) -> restarted"
new_env
make_archive "$(ver_line 5 5)"
sc_enabled; sc_state failed
run "$FETCH"
assert_eq "exit 0" 0 "$RC"
assert_eq "restarted once" 1 "$(restarts)"
check "reset-failed called" grep -q 'reset-failed soloist' "$FAKE_SC_DIR/calls.log"

section "same build is a no-op"
new_env
install_existing 5 5
make_archive "$(ver_line 5 5)"
sc_state active
run "$FETCH"
assert_eq "exit 0" 0 "$RC"
assert_eq "no restart" 0 "$(restarts)"
check "no prev created" test ! -e "$SOLOIST_BIN_DIR/soloist.prev"

section "--force reinstalls the same build"
new_env
install_existing 5 5
make_archive "$(ver_line 5 5)"
sc_state active; np idle
run "$FETCH" --force
assert_eq "exit 0" 0 "$RC"
check "prev kept" test -x "$SOLOIST_BIN_DIR/soloist.prev"
check "version.prev.json kept" test -f "$SOLOIST_DATA_DIR/version.prev.json"
assert_eq "restarted" 1 "$(restarts)"

section "newer build replaces, keeps prev"
new_env
install_existing 5 20
make_archive "$(ver_line 6 3)"
sc_state active; np idle
run "$FETCH"
assert_eq "exit 0" 0 "$RC"
assert_eq "new installed" "$(ver_line 6 3)" "$(installed_version)"
assert_eq "prev is old build" "$(ver_line 5 20)" "$("$SOLOIST_BIN_DIR/soloist.prev" --version)"
check "version.prev.json is old" grep -q "2.0.0.5 " "$SOLOIST_DATA_DIR/version.prev.json"
assert_eq "restarted" 1 "$(restarts)"

section "stale build (older than installed) rejected"
new_env
install_existing 7 10
make_archive "$(ver_line 6 20)"
sc_state active
run "$FETCH"
assert_eq "exit 4" 4 "$RC"
assert_eq "installed build untouched" "$(ver_line 7 10)" "$(installed_version)"
assert_eq "no restart" 0 "$(restarts)"

section "build 90+ days old rejected"
new_env
make_archive "$(ver_line 1 95)"
run "$FETCH"
assert_eq "exit 4" 4 "$RC"
check "nothing installed" test ! -e "$SOLOIST_BIN_DIR/soloist"
new_env
make_archive "$(ver_line 1 89)"
run "$FETCH"
assert_eq "89 days is accepted" 0 "$RC"

section "bad archives"
new_env
make_archive_nobin
run "$FETCH"
assert_eq "no soloist file -> 4" 4 "$RC"
new_env
make_archive_two "$(ver_line 1 1)"
run "$FETCH"
assert_eq "two soloist files -> 4" 4 "$RC"
check "nothing installed (two)" test ! -e "$SOLOIST_BIN_DIR/soloist"
new_env
make_archive_garbage
run "$FETCH"
assert_eq "not a tarball -> 4" 4 "$RC"
new_env
d="$T/a"; mkdir -p "$d"; printf '#!/bin/sh\nexit 3\n' > "$d/soloist"; chmod +x "$d/soloist"
tar -czf "$T/www/soloist_release_$(host_arch_name).tar.gz" -C "$d" soloist
run "$FETCH"
assert_eq "binary whose --version fails -> 4" 4 "$RC"

section "download problems"
new_env
run "$FETCH"
assert_eq "archive missing (curl error) -> 6" 6 "$RC"
new_env
SOLOIST_TEST_MODE='' run "$FETCH"
assert_eq "file:// refused outside test mode -> 5" 5 "$RC"
new_env
SOLOIST_BASE_URL="http://example.invalid" run "$FETCH"
assert_eq "plain http refused -> 5" 5 "$RC"
new_env
SOLOIST_BASE_URL="http://example.invalid" SOLOIST_TEST_MODE=1 run "$FETCH"
assert_eq "plain http refused even in test mode -> 5" 5 "$RC"

section "expired flag cleared only on success"
new_env
echo x > "$SOLOIST_DATA_DIR/expired"
make_archive_nobin
run "$FETCH"
assert_eq "failed fetch -> 4" 4 "$RC"
check "flag still there" test -f "$SOLOIST_DATA_DIR/expired"
make_archive "$(ver_line 2 1)"
run "$FETCH"
assert_eq "good fetch -> 0" 0 "$RC"
check "flag removed" test ! -e "$SOLOIST_DATA_DIR/expired"

section "restart deferred while playing"
new_env
install_existing 5 20
make_archive "$(ver_line 6 3)"
sc_state active; np playing
run "$FETCH"
assert_eq "exit 0" 0 "$RC"
check "restart-pending set" test -f "$SOLOIST_DATA_DIR/restart-pending"
assert_eq "no restart" 0 "$(restarts)"
assert_eq "new build installed" "$(ver_line 6 3)" "$(installed_version)"
assert_eq "prev = running build" "$(ver_line 5 20)" "$("$SOLOIST_BIN_DIR/soloist.prev" --version)"

section "second fetch while still pending keeps prev = running build"
make_archive "$(ver_line 7 1)"
run "$FETCH"
assert_eq "exit 0" 0 "$RC"
assert_eq "prev still the running build" "$(ver_line 5 20)" "$("$SOLOIST_BIN_DIR/soloist.prev" --version)"
check "still pending" test -f "$SOLOIST_DATA_DIR/restart-pending"

section "now-playing errors count as not playing"
new_env
install_existing 5 20
make_archive "$(ver_line 6 3)"
sc_state active; np playing; export FAKE_NP_EXIT=3
run "$FETCH"
assert_eq "exit 0" 0 "$RC"
assert_eq "restarted" 1 "$(restarts)"
check "no pending flag" test ! -e "$SOLOIST_DATA_DIR/restart-pending"
new_env
install_existing 5 20
make_archive "$(ver_line 6 3)"
sc_state active
SOLOIST_NOWPLAYING_CMD="$T/does-not-exist" run "$FETCH"
assert_eq "missing now-playing command: exit 0" 0 "$RC"
assert_eq "restarted" 1 "$(restarts)"

section "paused / idle do not defer"
new_env
install_existing 5 20
make_archive "$(ver_line 6 3)"
sc_state active; np paused
run "$FETCH"
assert_eq "restarted while paused" 1 "$(restarts)"

section "--restart-now ignores playing"
new_env
install_existing 5 20
make_archive "$(ver_line 6 3)"
sc_state active; np playing
run "$FETCH" --restart-now
assert_eq "exit 0" 0 "$RC"
assert_eq "restarted" 1 "$(restarts)"
check "no pending flag" test ! -e "$SOLOIST_DATA_DIR/restart-pending"

section "--no-restart"
new_env
install_existing 5 20
make_archive "$(ver_line 6 3)"
sc_state active; np idle
run "$FETCH" --no-restart
assert_eq "exit 0" 0 "$RC"
assert_eq "no restart" 0 "$(restarts)"
check "no pending flag" test ! -e "$SOLOIST_DATA_DIR/restart-pending"
assert_eq "new build installed" "$(ver_line 6 3)" "$(installed_version)"

section "running build near expiry: restart even while playing"
new_env
install_existing 5 85
make_archive "$(ver_line 6 3)"
sc_state active; np playing
run "$FETCH"
assert_eq "exit 0" 0 "$RC"
assert_eq "restarted" 1 "$(restarts)"

section "--apply-pending"
new_env
install_existing 6 3
write_version_json "$SOLOIST_DATA_DIR/version.prev.json" "$(ver_line 5 20)" "$(date_ago_iso 20)" parsed
touch "$SOLOIST_DATA_DIR/restart-pending"
sc_state active; np idle
run "$FETCH" --apply-pending
assert_eq "exit 0" 0 "$RC"
assert_eq "restarted when idle" 1 "$(restarts)"
check "pending cleared" test ! -e "$SOLOIST_DATA_DIR/restart-pending"
touch "$SOLOIST_DATA_DIR/restart-pending"; np playing
run "$FETCH" --apply-pending
assert_eq "still playing: no new restart" 1 "$(restarts)"
check "pending kept" test -f "$SOLOIST_DATA_DIR/restart-pending"
write_version_json "$SOLOIST_DATA_DIR/version.prev.json" "$(ver_line 5 86)" "$(date_ago_iso 86)" parsed
run "$FETCH" --apply-pending
assert_eq "running build 86 days old: restarts anyway" 2 "$(restarts)"
rm -f "$SOLOIST_DATA_DIR/restart-pending"
run "$FETCH" --apply-pending
assert_eq "nothing pending: no restart" 2 "$(restarts)"
check "apply-pending does not download" test ! -e "$SOLOIST_BIN_DIR/soloist.new.$$"

section "health check failure -> rollback, exit 7"
new_env
install_existing 5 20
make_archive "$(ver_line 6 3)"
sc_state active; np idle
sc_results failed active
run "$FETCH"
assert_eq "exit 7" 7 "$RC"
assert_eq "old binary restored" "$(ver_line 5 20)" "$(installed_version)"
check "version.json restored" grep -q "2.0.0.5 " "$SOLOIST_DATA_DIR/version.json"
assert_eq "restarted twice (new, then old)" 2 "$(restarts)"
check "rollback logged" grep -q 'ROLLING BACK' "$T/out"

section "crash loop (NRestarts grows) -> rollback"
new_env
install_existing 5 20
make_archive "$(ver_line 6 3)"
sc_state active; np idle
sc_results crashloop active
run "$FETCH"
assert_eq "exit 7" 7 "$RC"
assert_eq "old binary restored" "$(ver_line 5 20)" "$(installed_version)"

section "health failure, previous build expired -> no rollback"
new_env
install_existing 5 91
make_archive "$(ver_line 6 3)"
sc_state active; np idle
sc_results failed
run "$FETCH"
assert_eq "exit 7" 7 "$RC"
assert_eq "new binary left in place" "$(ver_line 6 3)" "$(installed_version)"
assert_eq "only one restart" 1 "$(restarts)"

section "health failure on first install (no prev)"
new_env
make_archive "$(ver_line 6 3)"
sc_enabled; sc_state failed; sc_results failed
run "$FETCH"
assert_eq "exit 7" 7 "$RC"
assert_eq "new binary kept" "$(ver_line 6 3)" "$(installed_version)"

section "usage"
new_env
run "$FETCH" --bogus
assert_eq "unknown option -> 64" 64 "$RC"

section "API key never in output"
new_env
printf "API_KEY='topsecretkey123'\nDEVICE_NAME='x'\n" > "$SOLOIST_CONF"
make_archive "$(ver_line 5 5)"
run "$FETCH"
check "key not in output" bash -c "! grep -q topsecretkey123 '$T/out'"

section "common: build_date_from_version"
# shellcheck source=../lib/soloist-common.sh
. "$REPO/lib/soloist-common.sh"
assert_eq "real format" "2026-08-19" "$(build_date_from_version 'soloist 2.0.0.5 build 1787148122 (20260819) (gb24005ef46) (linux/aarch64)')"
assert_eq "ISO format" "2026-08-19" "$(build_date_from_version 'soloist build 2026-08-19 x')"
assert_eq "no date" "" "$(build_date_from_version 'soloist 1.0')"
assert_eq "impossible date" "" "$(build_date_from_version 'soloist (20261340)')"
assert_eq "build number is not a date" "" "$(build_date_from_version 'soloist 1 build 1787148122')"

section "common: days_since"
assert_eq "today" 0 "$(days_since "$(date -u +%Y-%m-%d)")"
assert_eq "10 days" 10 "$(days_since "$(date_ago_iso 10)")"
assert_eq "future" "-5" "$(days_since "$(date -u -d '5 days' +%Y-%m-%d)")"
check "garbage fails" bash -c ". '$REPO/lib/soloist-common.sh'; ! days_since banana"

section "common: arch_name / elf_ok"
assert_eq "arch_name matches host" "$(host_arch_name)" "$(arch_name)"
mkdir -p "$T/uname"
fake_uname() { printf '#!/bin/sh\necho %s\n' "$1" > "$T/uname/uname"; chmod +x "$T/uname/uname"; }
fake_uname aarch64
OLDPATH=$PATH; PATH="$T/uname:$PATH"
printf '\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x03\x00\xb7\x00' > "$T/arm64.elf"
printf '\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x03\x00\x3e\x00' > "$T/x86.elf"
printf '\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x03\x00\x28\x00' > "$T/arm32.elf"
printf '\x7fELF\x02\x02\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x03\x00\xb7' > "$T/arm64.be.elf"
printf '#!/bin/sh\necho hi\n' > "$T/script"
check "aarch64 host accepts arm64 ELF" elf_ok "$T/arm64.elf"
if elf_ok "$T/x86.elf"; then bad "aarch64 host rejects x86_64 ELF"; else ok "aarch64 host rejects x86_64 ELF"; fi
if elf_ok "$T/arm32.elf"; then bad "aarch64 host rejects arm32 ELF"; else ok "aarch64 host rejects arm32 ELF"; fi
if elf_ok "$T/script"; then bad "shell script rejected"; else ok "shell script rejected"; fi
if elf_ok "$T/arm64.be.elf"; then ok "big-endian header is read correctly"; else bad "big-endian header is read correctly"; fi
if elf_ok "$T/does-not-exist"; then bad "missing file rejected"; else ok "missing file rejected"; fi
fake_uname armv7l
check "armv7l host accepts arm32 ELF" elf_ok "$T/arm32.elf"
fake_uname x86_64
check "x86_64 host accepts x86_64 ELF" elf_ok "$T/x86.elf"
PATH=$OLDPATH

section "real mode (not test mode): https URL, curl flags, ELF check"
new_env
export SOLOIST_TEST_MODE=
export SOLOIST_BASE_URL="https://soloist-builds.example.test/"
export FAKE_CURL_ARGS="$T/curl.args"
ln -s "$REPO/tests/fakes/agent1_curl" "$T/fakebin/curl"
ln -s "$REPO/tests/fakes/agent1_getent" "$T/fakebin/getent"
export FAKE_GETENT_COUNT="$T/getent.count"
make_archive "$(ver_line 5 5)"
FAKE_CURL_FILE="$T/www/soloist_release_$(host_arch_name).tar.gz"
export FAKE_CURL_FILE
run "$FETCH"
assert_eq "script payload fails ELF check -> 4" 4 "$RC"
check "ELF failure mentioned" grep -q 'not an ELF' "$T/out"
check "nothing installed" test ! -e "$SOLOIST_BIN_DIR/soloist"
for want in "--proto =https" "--tlsv1.2" "--fail" "--location" "--max-time 300" "--retry 5" "--retry-delay 5" "--retry-connrefused" \
            "https://soloist-builds.example.test/soloist_release_$(host_arch_name).tar.gz"; do
  check "curl called with: $want" grep -qF -- "$want" "$T/curl.args"
done
# a real ELF for this CPU passes (use the system tar); its --version has no
# build date, so this also covers the fallback date
d="$T/elfarch"; mkdir -p "$d"
cp "$(command -v tar)" "$d/soloist"
if "$d/soloist" --version >/dev/null 2>&1; then
  tar -czf "$T/real.tar.gz" -C "$d" soloist
  export FAKE_CURL_FILE="$T/real.tar.gz"
  run "$FETCH"
  assert_eq "real ELF accepted -> 0" 0 "$RC"
  check "fallback recorded" grep -q '"build_date_source": "fallback"' "$SOLOIST_DATA_DIR/version.json"
  check "fallback warning logged" grep -q 'could not parse a build date' "$T/out"
else
  ok "(skipped: system tar has no --version)"
fi
export FAKE_CURL_EXIT=6; unset FAKE_CURL_FILE
run "$FETCH"
assert_eq "curl exit 6 -> 3 (no network)" 3 "$RC"
export FAKE_CURL_EXIT=7
run "$FETCH"
assert_eq "curl exit 7 -> 3 (no network)" 3 "$RC"
export FAKE_CURL_EXIT=22
run "$FETCH"
assert_eq "curl exit 22 -> 6 (HTTP error)" 6 "$RC"

section "same build + expired flag: clear flag and restart (health check)"
new_env
install_existing 5 10
make_archive "$(ver_line 5 10)"
sc_state failed; sc_enabled
touch "$SOLOIST_DATA_DIR/expired"
run "$FETCH" --restart-now
assert_eq "exit 0" 0 "$RC"
assert_eq "restarted once" 1 "$(restarts)"
check "expired flag cleared" test ! -e "$SOLOIST_DATA_DIR/expired"
check "health check ran" grep -q 'health check passed' "$T/out"
check "no prev created for same build" test ! -e "$SOLOIST_BIN_DIR/soloist.prev"
# the flag alone (no --restart-now), while something plays: still restarts
new_env
install_existing 5 10
make_archive "$(ver_line 5 10)"
sc_state active; np playing
touch "$SOLOIST_DATA_DIR/expired"
run "$FETCH"
assert_eq "flag alone: exit 0" 0 "$RC"
assert_eq "flag alone: restart is deferred while playing" 0 "$(restarts)"
check "flag cleared" test ! -e "$SOLOIST_DATA_DIR/expired"
check "pending set" test -f "$SOLOIST_DATA_DIR/restart-pending"

section "same build + --restart-now (no flag) restarts"
new_env
install_existing 5 10
make_archive "$(ver_line 5 10)"
sc_state active; np playing
run "$FETCH" --restart-now
assert_eq "exit 0" 0 "$RC"
assert_eq "restarted" 1 "$(restarts)"

section "same build + expired flag + --no-restart: flag cleared, no restart"
new_env
install_existing 5 10
make_archive "$(ver_line 5 10)"
sc_state active; np idle
touch "$SOLOIST_DATA_DIR/expired"
run "$FETCH" --no-restart
assert_eq "exit 0" 0 "$RC"
assert_eq "no restart" 0 "$(restarts)"
check "flag cleared" test ! -e "$SOLOIST_DATA_DIR/expired"

section "stale restart-pending (service not active) does not freeze .prev"
new_env
install_existing 5 20
cp "$SOLOIST_BIN_DIR/soloist" "$SOLOIST_BIN_DIR/soloist.old"
touch "$SOLOIST_DATA_DIR/restart-pending"
sc_state inactive
make_archive "$(ver_line 6 3)"
run "$FETCH" --no-restart
assert_eq "exit 0" 0 "$RC"
assert_eq ".prev is the previously installed build" "$(ver_line 5 20)" "$("$SOLOIST_BIN_DIR/soloist.prev" --version)"
check "version.prev.json is the previous build" grep -q "2.0.0.5 " "$SOLOIST_DATA_DIR/version.prev.json"
# and with the service active, .prev is left alone (existing behaviour)
new_env
install_existing 5 20
cp "$SOLOIST_BIN_DIR/soloist" "$SOLOIST_BIN_DIR/soloist.prev"
cp "$SOLOIST_DATA_DIR/version.json" "$SOLOIST_DATA_DIR/version.prev.json"
install_existing 6 3
touch "$SOLOIST_DATA_DIR/restart-pending"
sc_state active; np playing
make_archive "$(ver_line 7 1)"
run "$FETCH" --no-restart
assert_eq ".prev untouched while pending and active" "$(ver_line 5 20)" "$("$SOLOIST_BIN_DIR/soloist.prev" --version)"

section "rollback records the rejected build; later fetches skip it"
new_env
install_existing 5 20
make_archive "$(ver_line 6 3)"
sc_state active; np idle
sc_results failed active
run "$FETCH"
assert_eq "exit 7" 7 "$RC"
check "rejected-build written" grep -qF "2.0.0.6 " "$SOLOIST_DATA_DIR/rejected-build"
sc_state active
R0=$(restarts)
run "$FETCH"
assert_eq "same bad build again: exit 0" 0 "$RC"
check "logged as skipped" grep -q 'not installing it again' "$T/out"
assert_eq "old build still installed" "$(ver_line 5 20)" "$(installed_version)"
assert_eq "no restart" "$R0" "$(restarts)"
run "$FETCH" --force
assert_eq "--force installs it: exit 0" 0 "$RC"
assert_eq "bad build installed by force" "$(ver_line 6 3)" "$(installed_version)"
check "rejected-build cleared after force install" test ! -e "$SOLOIST_DATA_DIR/rejected-build"
# a different build clears the record
echo "soloist 2.0.0.6 build 1 (20200101) (x) (y)" > "$SOLOIST_DATA_DIR/rejected-build"
make_archive "$(ver_line 8 1)"
run "$FETCH" --no-restart
assert_eq "different build installs" "$(ver_line 8 1)" "$(installed_version)"
check "rejected-build removed" test ! -e "$SOLOIST_DATA_DIR/rejected-build"

section "network wait (fake getent and curl, https mode)"
new_env
export SOLOIST_TEST_MODE=
export SOLOIST_BASE_URL="https://soloist-builds.example.test"
export FAKE_CURL_ARGS="$T/curl.args"
ln -s "$REPO/tests/fakes/agent1_curl" "$T/fakebin/curl"
ln -s "$REPO/tests/fakes/agent1_getent" "$T/fakebin/getent"
export FAKE_GETENT_COUNT="$T/getent.count"
export SOLOIST_NET_STEP=1 SOLOIST_NET_WAIT=3
# only the CDN host is looked up
make_archive "$(ver_line 5 5)"
FAKE_CURL_FILE="$T/www/soloist_release_$(host_arch_name).tar.gz"
export FAKE_CURL_FILE
export FAKE_GETENT_FAILS=2
run "$FETCH" --no-restart
check "getent looked up the CDN host" grep -qx 'hosts soloist-builds.example.test' "$FAKE_GETENT_COUNT.args"
assert_eq "resolved on the 3rd try" 3 "$(cat "$FAKE_GETENT_COUNT")"
check "curl was called after the wait" test -s "$T/curl.args"
check "waiting is logged" grep -q 'Waiting for the network' "$T/out"
assert_eq "fake script payload fails ELF check -> 4 (got past the network step)" 4 "$RC"
rm -f "$T/curl.args" "$FAKE_GETENT_COUNT"
export FAKE_GETENT_FAILS=always
run "$FETCH" --no-restart
assert_eq "never resolves -> exit 3" 3 "$RC"
check "curl not called" test ! -e "$T/curl.args"
check "gave up message" grep -q 'no network' "$T/out"
assert_eq "tried 4 times (0..3 s)" 4 "$(cat "$FAKE_GETENT_COUNT")"
unset FAKE_GETENT_FAILS SOLOIST_NET_STEP SOLOIST_NET_WAIT

finish
