# shellcheck shell=bash
# Shared test helpers for agent 1's tests (fetch / update / start).
# Every path variable points into a temp dir; fakes come first in PATH.
# Nothing here touches the real home, systemd or network.

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
PASS=0
FAIL=0
TMPS=()
cleanup_tmps() { local d; for d in "${TMPS[@]}"; do rm -rf "$d"; done; }
trap cleanup_tmps EXIT

ok() { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }
check() { # check "desc" command...
  local d=$1; shift
  if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi
}
assert_eq() { # assert_eq "desc" expected actual
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected '$2', got '$3')"; fi
}
section() { printf '\n== %s\n' "$1"; }
finish() {
  printf '\n%s: %d passed, %d failed\n' "$(basename "$0")" "$PASS" "$FAIL"
  [ "$FAIL" -eq 0 ]
  exit $?
}

# New isolated environment. Sets T and exports every SOLOIST_* path variable.
new_env() {
  T=$(mktemp -d)
  TMPS+=("$T")
  mkdir -p "$T/fakebin" "$T/bin" "$T/data" "$T/cache" "$T/sc" "$T/pi" "$T/www" "$T/cfg"
  ln -s "$REPO/tests/fakes/agent1_systemctl" "$T/fakebin/systemctl"
  export PATH="$T/fakebin:${ORIG_PATH:-$PATH}"
  export SOLOIST_AUTOUPDATE_HOME="$T/pi"
  export SOLOIST_CONF="$T/cfg/soloist.conf"
  export SOLOIST_BIN_DIR="$T/bin"
  export SOLOIST_DATA_DIR="$T/data"
  export SOLOIST_CACHE_DIR="$T/cache"
  export SOLOIST_BASE_URL="file://$T/www"
  export SOLOIST_HEALTH_WAIT=0
  export SOLOIST_TEST_MODE=1
  export SOLOIST_NOWPLAYING_CMD="$REPO/tests/fakes/agent1_nowplaying"
  export FAKE_SC_DIR="$T/sc"
  export FAKE_NP_STATUS="$T/np_status"
  export FAKE_FETCH_LOG="$T/fetch.log"
  export HOME="$T/home"
  mkdir -p "$HOME"
  echo inactive > "$FAKE_SC_DIR/state"
  echo 0 > "$FAKE_SC_DIR/nrestarts"
  : > "$FAKE_SC_DIR/calls.log"
  unset FAKE_NP_EXIT FAKE_FETCH_EXIT FAKE_SOLOIST_OUT FAKE_SOLOIST_EXIT FAKE_SOLOIST_SLEEP FAKE_SOLOIST_TERM_EXIT
}
ORIG_PATH=$PATH

sc_state() { echo "$1" > "$FAKE_SC_DIR/state"; }
sc_enabled() { : > "$FAKE_SC_DIR/enabled"; }
sc_results() { printf '%s\n' "$@" > "$FAKE_SC_DIR/restart_results"; }
restarts() { if [ -f "$FAKE_SC_DIR/restarts.log" ]; then wc -l < "$FAKE_SC_DIR/restarts.log" | tr -d ' '; else echo 0; fi; }
np() { echo "$1" > "$FAKE_NP_STATUS"; }

date_ago() { date -u -d "$1 days ago" +%Y%m%d; }       # 20260819
date_ago_iso() { date -u -d "$1 days ago" +%Y-%m-%d; } # 2026-08-19

# ver_line SEQ DAYS_AGO -> a --version line for build "2.0.0.SEQ"
ver_line() {
  printf 'soloist 2.0.0.%s build 1787148122 (%s) (gb24005ef46) (linux/aarch64)' "$1" "$(date_ago "$2")"
}

# write_fake_soloist PATH "VERSION LINE"
write_fake_soloist() {
  {
    printf '#!/bin/bash\nV=%q\n' "$2"
    cat <<'BODY'
if [ "${1:-}" = "--version" ]; then echo "$V"; exit 0; fi
if [ -n "${FAKE_SOLOIST_OUT:-}" ]; then printf '%s\n' "$@" > "$FAKE_SOLOIST_OUT"; fi
if [ -n "${FAKE_SOLOIST_SLEEP:-}" ]; then
  sleep 30 & SP=$!
  trap 'echo got-term > "$FAKE_SOLOIST_OUT.term"; kill $SP 2>/dev/null; exit "${FAKE_SOLOIST_TERM_EXIT:-0}"' TERM INT
  : > "$FAKE_SOLOIST_OUT.started"
  wait $SP
fi
exit "${FAKE_SOLOIST_EXIT:-0}"
BODY
  } > "$1"
  chmod 755 "$1"
}

host_arch_name() {
  case "$(uname -m)" in
    aarch64|arm64) echo arm64 ;;
    armv7l|armv6l|armv8l) echo arm32 ;;
    x86_64|amd64) echo x86_64 ;;
  esac
}

# make_archive "VERSION LINE" : puts a good archive into $T/www
make_archive() {
  local d="$T/arch.$RANDOM"
  mkdir -p "$d"
  write_fake_soloist "$d/soloist" "$1"
  tar -czf "$T/www/soloist_release_$(host_arch_name).tar.gz" -C "$d" soloist
}
make_archive_nobin() {
  local d="$T/arch.$RANDOM"
  mkdir -p "$d"
  echo hi > "$d/README"
  tar -czf "$T/www/soloist_release_$(host_arch_name).tar.gz" -C "$d" README
}
make_archive_two() {
  local d="$T/arch.$RANDOM"
  mkdir -p "$d/a" "$d/b"
  write_fake_soloist "$d/a/soloist" "$1"
  write_fake_soloist "$d/b/soloist" "$1"
  tar -czf "$T/www/soloist_release_$(host_arch_name).tar.gz" -C "$d" a b
}
make_archive_garbage() {
  echo "this is not a tarball" > "$T/www/soloist_release_$(host_arch_name).tar.gz"
}

# write_version_json FILE "VERSION LINE" BUILD_DATE_ISO SOURCE
write_version_json() {
  cat > "$1" <<JSON
{
  "version": "$2",
  "build_date": "$3",
  "build_date_source": "$4",
  "installed_at": "2026-01-01T00:00:00Z",
  "arch": "$(host_arch_name)"
}
JSON
}

# install_existing SEQ DAYS_AGO [SOURCE] : an installed build, as soloist-fetch would leave it
install_existing() {
  local v
  v=$(ver_line "$1" "$2")
  write_fake_soloist "$SOLOIST_BIN_DIR/soloist" "$v"
  write_version_json "$SOLOIST_DATA_DIR/version.json" "$v" "$(date_ago_iso "$2")" "${3:-parsed}"
}

installed_version() { "$SOLOIST_BIN_DIR/soloist" --version 2>/dev/null; }

# run CMD... : runs it, output in $T/out, exit status in $RC
run() {
  "$@" > "$T/out" 2>&1
  RC=$?
}
