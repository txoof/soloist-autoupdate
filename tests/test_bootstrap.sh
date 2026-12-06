#!/usr/bin/env bash
# Tests for the curl|bash bootstrap, the move from the old name (soloist-pi)
# and the deprecated SOLOIST_PI_HOME. HOME is a temp dir; curl, sudo, apt-get,
# systemctl, loginctl, wpctl, pw-dump and dpkg-query are fakes. No network.
set -u
ROOT=$(dirname "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")")
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fails=0
ok() { echo "ok   - $*"; }
bad() { echo "FAIL - $*"; fails=$((fails + 1)); }
check() { local n=$1; shift; if "$@"; then ok "$n"; else bad "$n"; fi; }

if [ "$(id -u)" -eq 0 ]; then echo "skip - running as root"; exit 0; fi

FAKES=$TMP/fakes
mkdir -p "$FAKES" "$TMP/tmpd"
export FAKE_LOG=$TMP/calls.log
for c in sudo apt-get loginctl wpctl systemctl; do
    cat >"$FAKES/$c" <<'FAKE'
#!/bin/sh
n=$(basename "$0")
echo "$n $*" >>"$FAKE_LOG"
[ "$1" = "--user" ] && shift
case "$n:$1" in
    loginctl:show-user) echo yes ;;
    systemctl:is-active | systemctl:is-enabled)
        for a in "$@"; do u=$a; done
        case " ${FAKE_ACTIVE:-} " in *" $u "*) exit 0 ;; *) exit 1 ;; esac ;;
esac
exit 0
FAKE
    chmod +x "$FAKES/$c"
done
printf '#!/bin/sh\nprintf "install ok installed"\n' >"$FAKES/dpkg-query"
# shellcheck disable=SC2016  # variable must expand in the fake, not here
printf '#!/bin/sh\ncat "$FAKE_PWDUMP"\n' >"$FAKES/pw-dump"
# Fake curl: logs its arguments, copies the local tarball to the --output path.
cat >"$FAKES/curl" <<'FAKE'
#!/bin/sh
echo "curl $*" >>"$FAKE_LOG"
[ -z "${FAKE_CURL_FAIL:-}" ] || exit 22
out=
while [ $# -gt 0 ]; do
    case $1 in --output | -o) out=$2; shift ;; esac
    shift
done
cp "$FAKE_TARBALL" "$out"
FAKE
chmod +x "$FAKES"/*
echo '[{"id": 42, "type": "PipeWire:Interface:Node", "info": {"props": {"media.class": "Audio/Sink", "node.name": "hifiberry"}}}]' >"$TMP/pwdump.json"

# Local tarball of the repository, shaped like GitHub's (one top folder).
mkdir -p "$TMP/tarsrc/soloist-autoupdate-main"
for f in install.sh uninstall.sh bin lib systemd config; do cp -a "$ROOT/$f" "$TMP/tarsrc/soloist-autoupdate-main/"; done
tar -czf "$TMP/repo.tar.gz" -C "$TMP/tarsrc" soloist-autoupdate-main
export FAKE_TARBALL=$TMP/repo.tar.gz

DUMMY_KEY=$(printf "dummy%.0s" 1 2 3 4)
new_home() { H=$(mktemp -d "$TMP/home.XXXXXX"); : >"$FAKE_LOG"; }
# inst_env ARGS... : run "bash" with a clean environment; extra env via IE_EXTRA array.
IE_EXTRA=()
cenv() {
    env -i HOME="$H" PATH="$FAKES:$PATH" FAKE_LOG="$FAKE_LOG" FAKE_TARBALL="$FAKE_TARBALL" \
        FAKE_PWDUMP="$TMP/pwdump.json" FAKE_ACTIVE="${FAKE_ACTIVE:-}" FAKE_CURL_FAIL="${FAKE_CURL_FAIL:-}" TMPDIR="$TMP/tmpd" \
        SOLOIST_INSTALL_SKIP_CHECKS=1 SOLOIST_ASOUND_CONF="$TMP/none/asound.conf" \
        SOLOIST_API_KEY="$DUMMY_KEY" SOLOIST_TEST_MODE=1 \
        SOLOIST_BASE_URL="file://$TMP/nowhere" \
        ${IE_EXTRA[@]+"${IE_EXTRA[@]}"} "$@"
}

# ---- bootstrap: piped from curl
new_home
OUT=$TMP/pipe.txt
cenv bash -s -- --dry-run --yes <"$ROOT/install.sh" >"$OUT" 2>&1
check "piped run exits 0" test $? -eq 0
check "piped run: downloads from the GitHub archive URL" \
    grep -q 'curl .*https://github.com/txoof/soloist-autoupdate/archive/refs/heads/main.tar.gz' "$FAKE_LOG"
check "piped run: curl is HTTPS-only and fails on errors" grep -Eq 'curl .*--proto =https.* --fail ' "$FAKE_LOG"
check "piped run: the copy of install.sh ran (dry-run)" grep -q 'DRY RUN' "$OUT"
check "piped run: args pass through" grep -q '\[dry-run\] would run' "$OUT"
check "piped run: HOME untouched" test -z "$(find "$H" -mindepth 1 | head -n 1)"
check "piped run: temp dir removed" test -z "$(ls -A "$TMP/tmpd")"

new_home
IE_EXTRA=(SOLOIST_AUTOUPDATE_REF=v1.2)
cenv bash -s -- --dry-run --yes <"$ROOT/install.sh" >"$OUT" 2>&1
check "ref variable selects another archive" grep -q 'refs/heads/v1.2.tar.gz' "$FAKE_LOG"
new_home
IE_EXTRA=('SOLOIST_AUTOUPDATE_REF=../evil;x')
cenv bash -s -- --dry-run --yes <"$ROOT/install.sh" >"$OUT" 2>&1
check "bad ref is refused" test $? -ne 0
check "bad ref: nothing downloaded" bash -c "! grep -q '^curl' '$FAKE_LOG'"
IE_EXTRA=()

new_home
FAKE_CURL_FAIL=1 cenv bash -s -- --dry-run --yes <"$ROOT/install.sh" >"$OUT" 2>&1
check "download failure exits non-zero" test $? -ne 0
check "download failure: installer not run" bash -c "! grep -q 'DRY RUN' '$OUT'"

# A pipe that stops half way must not run anything.
new_home
head -n 150 "$ROOT/install.sh" >"$TMP/cut.sh"
cenv bash -s -- --dry-run --yes <"$TMP/cut.sh" >"$OUT" 2>&1
check "cut-off download exits non-zero" test $? -ne 0
check "cut-off download runs nothing" bash -c "! grep -q 'DRY RUN' '$OUT' && ! grep -q '^curl' '$FAKE_LOG'"

# Prompts work when piped: the copy reads answers from SOLOIST_TTY (stands in for /dev/tty).
new_home
printf 'My Pi\n' >"$TMP/tty.txt"
IE_EXTRA=(SOLOIST_TTY="$TMP/tty.txt" SOLOIST_API_KEY=)
printf 'KEYKEYKEYKEYKEYKEY1\n' >>"$TMP/tty.txt"
cenv bash -s -- <"$ROOT/install.sh" >"$OUT" 2>&1
check "piped run asks questions (name taken from the terminal)" grep -q "DEVICE_NAME='My Pi'" "$H/.config/soloist/soloist.conf"
check "piped run: key written, never printed" bash -c "grep -q \"API_KEY='KEYKEYKEYKEYKEYKEY1'\" '$H/.config/soloist/soloist.conf' && ! grep -q KEYKEYKEYKEYKEYKEY1 '$OUT'"
IE_EXTRA=()

# From a checkout: no download.
new_home
cenv bash "$ROOT/install.sh" --dry-run --yes >"$OUT" 2>&1
check "checkout run: no download" bash -c "! grep -q '^curl' '$FAKE_LOG'"

# ---- migration from soloist-pi
mkold() {
    new_home
    OLD=$H/.local/share/soloist-pi
    mkdir -p "$OLD/bin" "$OLD/lib" "$H/.local/bin" "$H/.config/systemd/user" "$H/.config/soloist"
    echo old >"$OLD/bin/soloist-ctl"
    echo old >"$OLD/bin/soloist-retired"
    ln -s "$OLD/bin/soloist-ctl" "$H/.local/bin/soloist-ctl"
    ln -s "$OLD/bin/soloist-retired" "$H/.local/bin/soloist-retired"
    ln -s /usr/bin/true "$H/.local/bin/unrelated"
    echo binary >"$H/.local/bin/soloist"
    echo "DEVICE_NAME='keep'" >"$H/.config/soloist/soloist.conf"
    printf '[Service]\nExecStart=%%h/.local/share/soloist-pi/bin/start-soloist\n' >"$H/.config/systemd/user/soloist.service"
    printf '[Service]\nExecStart=%%h/.local/share/soloist-pi/bin/custom\n' >"$H/.config/systemd/user/extra.service"
}
mkold
NEW=$H/.local/share/soloist-autoupdate
FAKE_ACTIVE='soloist.service' cenv bash "$ROOT/install.sh" --yes --no-squeezelite >"$OUT" 2>&1
check "migration: install exits 0" test $? -eq 0
check "migration: old dir removed" test ! -e "$H/.local/share/soloist-pi"
check "migration: new dir installed" test -x "$NEW/bin/soloist-ctl"
check "migration: link replaced" test "$(readlink "$H/.local/bin/soloist-ctl")" = "$NEW/bin/soloist-ctl"
check "migration: link to a removed command is deleted" test ! -e "$H/.local/bin/soloist-retired" -a ! -L "$H/.local/bin/soloist-retired"
check "migration: unrelated link kept" test "$(readlink "$H/.local/bin/unrelated")" = /usr/bin/true
check "migration: soloist binary kept" test "$(cat "$H/.local/bin/soloist")" = binary
check "migration: config kept" grep -q "DEVICE_NAME='keep'" "$H/.config/soloist/soloist.conf"
check "migration: soloist.service points to new dir" grep -q 'soloist-autoupdate/bin/start-soloist' "$H/.config/systemd/user/soloist.service"
check "migration: extra unit rewritten" grep -q 'soloist-autoupdate/bin/custom' "$H/.config/systemd/user/extra.service"
check "migration: no unit mentions the old dir" bash -c "! grep -rq 'soloist-pi' '$H/.config/systemd/user'"
check "migration: daemon-reload ran" grep -q 'systemctl --user daemon-reload' "$FAKE_LOG"
check "migration: active soloist restarted" grep -q 'systemctl --user restart soloist.service' "$FAKE_LOG"
: >"$FAKE_LOG"
cenv bash "$ROOT/install.sh" --yes --no-squeezelite >"$OUT" 2>&1
check "migration: second run exits 0" test $? -eq 0
check "migration: second run does nothing about the old name" bash -c "! grep -q 'old name' '$OUT'"
check "migration: second run keeps links" test "$(readlink "$H/.local/bin/soloist-ctl")" = "$NEW/bin/soloist-ctl"

mkold
cenv bash "$ROOT/install.sh" --dry-run --yes --no-squeezelite >"$OUT" 2>&1
check "migration dry-run: old dir kept" test -d "$H/.local/share/soloist-pi"
check "migration dry-run: announces removal" grep -q 'would run: rm -rf -- .*soloist-pi' "$OUT"
check "migration dry-run: old link unchanged" test "$(readlink "$H/.local/bin/soloist-ctl")" = "$OLD/bin/soloist-ctl"

# uninstall also removes the old dir
mkold
env -i HOME="$H" PATH="$FAKES:$PATH" FAKE_LOG="$FAKE_LOG" bash "$ROOT/uninstall.sh" --yes >"$OUT" 2>&1
check "uninstall: old dir removed" test ! -e "$H/.local/share/soloist-pi"
check "uninstall: old link removed" test ! -L "$H/.local/bin/soloist-ctl"
check "uninstall: unrelated link kept" test -L "$H/.local/bin/unrelated"

# ---- old asound backup name
new_home
mkdir -p "$TMP/none"
echo x >"$TMP/none/asound.conf"
echo y >"$TMP/none/asound.conf.pre-soloist-pi"
cenv bash "$ROOT/install.sh" --dry-run --yes --no-squeezelite >"$OUT" 2>&1
check "old asound backup name counts as existing backup" grep -q 'A backup already exists' "$OUT"
rm -f "$TMP/none/asound.conf"
cenv bash "$ROOT/install.sh" --dry-run --yes --no-squeezelite >"$OUT" 2>&1
check "old asound backup, conf gone: already done" grep -q 'Already done earlier' "$OUT"
rm -rf "$TMP/none"

# ---- deprecated SOLOIST_PI_HOME
new_home
IE_EXTRA=(SOLOIST_PI_HOME="$TMP/oldvar")
cenv bash "$ROOT/install.sh" --dry-run --yes --no-squeezelite >"$OUT" 2>&1
check "SOLOIST_PI_HOME still used" grep -q "mkdir -p $TMP/oldvar/bin" "$OUT"
check "SOLOIST_PI_HOME warns it is deprecated" grep -q 'SOLOIST_PI_HOME is deprecated' "$OUT"
IE_EXTRA=(SOLOIST_PI_HOME="$TMP/oldvar" SOLOIST_AUTOUPDATE_HOME="$TMP/newvar")
cenv bash "$ROOT/install.sh" --dry-run --yes --no-squeezelite >"$OUT" 2>&1
check "SOLOIST_AUTOUPDATE_HOME wins over the old name" grep -q "mkdir -p $TMP/newvar/bin" "$OUT"
check "no deprecation warning when the new name is set" bash -c "! grep -q 'is deprecated' '$OUT'"
IE_EXTRA=()
# shellcheck disable=SC2016  # expands in the child shell
got=$(env -i HOME="$H" SOLOIST_PI_HOME=/x/old bash -c '. "$1"; echo "$SOLOIST_AUTOUPDATE_HOME"' _ "$ROOT/lib/soloist-common.sh")
check "common.sh: old variable used as fallback" test "$got" = /x/old
# shellcheck disable=SC2016  # expands in the child shell
got=$(env -i HOME="$H" SOLOIST_PI_HOME=/x/old SOLOIST_AUTOUPDATE_HOME=/x/new bash -c '. "$1"; echo "$SOLOIST_AUTOUPDATE_HOME"' _ "$ROOT/lib/soloist-common.sh")
check "common.sh: new variable wins" test "$got" = /x/new
# shellcheck disable=SC2016  # expands in the child shell
got=$(env -i HOME="$H" bash -c '. "$1"; echo "$SOLOIST_AUTOUPDATE_HOME"' _ "$ROOT/lib/soloist-common.sh")
check "common.sh: default path uses the new name" test "$got" = "$H/.local/share/soloist-autoupdate"

if [ "$fails" -eq 0 ]; then echo "All bootstrap tests passed."; else echo "$fails bootstrap test(s) failed."; fi
[ "$fails" -eq 0 ]
