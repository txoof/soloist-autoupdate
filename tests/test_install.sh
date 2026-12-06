#!/usr/bin/env bash
# Tests for install.sh and uninstall.sh. Only --dry-run and the config writer
# are exercised. Nothing here touches the real system: HOME is a temp dir and
# sudo, apt-get, systemctl, loginctl, wpctl and pw-dump are fakes that log.
set -u
ROOT=$(dirname "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")")
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fails=0
ok() { echo "ok   - $*"; }
bad() { echo "FAIL - $*"; fails=$((fails + 1)); }
check() { # name, command...
    local n=$1
    shift
    if "$@"; then ok "$n"; else bad "$n"; fi
}

if [ "$(id -u)" -eq 0 ]; then
    echo "skip - running as root"
    exit 0
fi

# ---- fakes
FAKES=$TMP/fakes
mkdir -p "$FAKES"
export FAKE_LOG=$TMP/calls.log
for c in sudo apt-get loginctl wpctl systemctl; do
    cat >"$FAKES/$c" <<'FAKE'
#!/bin/sh
n=$(basename "$0")
echo "$n $*" >>"$FAKE_LOG"
[ "$1" = "--user" ] && shift
case "$n:$1" in
    loginctl:show-user) echo "${FAKE_LINGER:-no}" ;;
    systemctl:is-active | systemctl:is-enabled)
        # arguments after options: unit name
        for a in "$@"; do u=$a; done
        case " $FAKE_ACTIVE " in *" $u "*) exit 0 ;; *) exit 1 ;; esac ;;
    systemctl:list-unit-files)
        for a in "$@"; do case $a in --*|list-unit-files) ;; *) u=$a ;; esac; done
        case " $FAKE_ACTIVE " in *" $u "*) echo "$u enabled enabled" ;; esac ;;
esac
exit 0
FAKE
    chmod +x "$FAKES/$c"
done
cat >"$FAKES/dpkg-query" <<'FAKE'
#!/bin/sh
if [ "${FAKE_PKGS:-none}" = all ]; then printf 'install ok installed'; exit 0; fi
exit 1
FAKE
cat >"$FAKES/pw-dump" <<'FAKE'
#!/bin/sh
[ -n "${FAKE_PWDUMP:-}" ] && cat "$FAKE_PWDUMP" || echo '[]'
FAKE
chmod +x "$FAKES/dpkg-query" "$FAKES/pw-dump"
cat >"$TMP/pwdump.json" <<'JSON'
[{"id": 42, "type": "PipeWire:Interface:Node",
  "info": {"props": {"media.class": "Audio/Sink",
    "node.name": "alsa_output.platform-soc_sound.stereo-fallback",
    "api.alsa.card.name": "snd_rpi_hifiberry_dacplus"}}},
 {"id": 43, "type": "PipeWire:Interface:Node",
  "info": {"props": {"media.class": "Audio/Sink", "node.name": "other"}}}]
JSON

new_home() { H=$(mktemp -d "$TMP/home.XXXXXX"); : >"$FAKE_LOG"; }
dry() { # runs installer dry-run with temp HOME; output in $OUT
    OUT=$TMP/out.txt
    env -i HOME="$H" PATH="$FAKES:$PATH" FAKE_LOG="$FAKE_LOG" \
        SOLOIST_INSTALL_SKIP_CHECKS=1 SOLOIST_ASOUND_CONF="$TMP/asound.conf" \
        FAKE_PKGS="${FAKE_PKGS:-none}" FAKE_LINGER="${FAKE_LINGER:-no}" \
        FAKE_ACTIVE="${FAKE_ACTIVE:-}" FAKE_PWDUMP="${FAKE_PWDUMP:-}" \
        SOLOIST_API_KEY="${KEYVAL:-}" ${SOLOIST_BIN_DIR:+SOLOIST_BIN_DIR="$SOLOIST_BIN_DIR"} \
        bash "$ROOT/install.sh" --dry-run "$@" >"$OUT" 2>&1
}
home_empty() { [ -z "$(find "$H" -mindepth 1 | head -n 1)" ]; }

# ---- help and bad flag
bash "$ROOT/install.sh" --help >"$TMP/help.txt" 2>&1
check "--help exits 0" test $? -eq 0
bash "$ROOT/install.sh" --bogus >/dev/null 2>&1
check "unknown flag exits 2" test $? -eq 2

# ---- dry run, fresh system
new_home
rm -f "$TMP/asound.conf"
echo "pcm.!default dmix" >"$TMP/asound.conf"
KEYVAL='SECRET-KEY-123' FAKE_ACTIVE='librespot.service' FAKE_PWDUMP=$TMP/pwdump.json dry --yes
check "dry-run exits 0" test $? -eq 0
check "dry-run leaves HOME empty" home_empty
check "dry-run asound.conf not moved" test -f "$TMP/asound.conf"
check "dry-run prints apt command" grep -q 'would run with sudo: apt-get install -y pipewire' "$OUT"
check "dry-run prints linger" grep -q 'enable-linger' "$OUT"
check "dry-run prints asound move" grep -q 'mv .*asound.conf.*pre-soloist-autoupdate' "$OUT"
check "dry-run finds hifiberry sink" grep -q 'wpctl set-default 42' "$OUT"
check "dry-run sets sink volume" grep -q 'wpctl set-volume 42 1.0' "$OUT"
check "dry-run warns about librespot" grep -q 'librespot is running' "$OUT"
check "dry-run does not print the key" bash -c "! grep -q SECRET-KEY-123 '$OUT'"
check "dry-run does not log the key" bash -c "! grep -q SECRET-KEY-123 '$FAKE_LOG'"
check "dry-run default name uses hostname" grep -q "$(hostname -s) Spotify" "$OUT"
check "dry-run prints final instructions" grep -q 'soloist-nowplaying' "$OUT"
check "dry-run: no sudo executed" bash -c "! grep -q '^sudo' '$FAKE_LOG'"
check "dry-run: no apt executed" bash -c "! grep -q '^apt-get' '$FAKE_LOG'"
check "dry-run: no wpctl set executed" bash -c "! grep -q '^wpctl set' '$FAKE_LOG'"
check "dry-run: no systemctl change executed" bash -c "! grep -Eq '^systemctl.* (enable|disable|stop|start|restart|daemon-reload)' '$FAKE_LOG'"

# ---- dry run, everything already done
new_home
rm -f "$TMP/asound.conf"
mkdir -p "$H/.config/pipewire/pipewire.conf.d" "$H/.config/soloist"
cp "$ROOT/config/pipewire/10-allowed-rates.conf" "$H/.config/pipewire/pipewire.conf.d/"
echo "DEVICE_NAME='x'" >"$H/.config/soloist/soloist.conf"
FAKE_PKGS=all FAKE_LINGER=yes dry --yes
check "idempotent dry-run exits 0" test $? -eq 0
check "idempotent: no apt" bash -c "! grep -q 'apt-get' '$OUT'"
check "idempotent: no linger" bash -c "! grep -q 'enable-linger' '$OUT'"
check "idempotent: no asound move" bash -c "! grep -q 'with sudo: mv' '$OUT'"
check "idempotent: drop-in not copied" bash -c "! grep -q 'would run: cp .*10-allowed-rates' '$OUT'"
check "idempotent: config kept" grep -q 'Config already exists' "$OUT"
check "idempotent: no sudo at all" bash -c "! grep -q 'with sudo' '$OUT'"

# ---- squeezelite migration (dry-run)
new_home
FAKE_ACTIVE='squeezelite.service' dry --yes
check "squeezelite: stop is separate" grep -q 'with sudo: systemctl stop squeezelite' "$OUT"
check "squeezelite: disable is separate" grep -q 'with sudo: systemctl disable squeezelite' "$OUT"
FAKE_ACTIVE='squeezelite.service' dry --yes --no-squeezelite
check "--no-squeezelite skips migration" bash -c "! grep -q 'systemctl stop squeezelite' '$OUT'"

# ---- asound.conf only moves when squeezelite no longer needs it
new_home
echo "pcm.!default dmix" >"$TMP/asound.conf"
FAKE_ACTIVE='squeezelite.service' dry --yes --no-squeezelite
check "system squeezelite not migrated: asound.conf left" bash -c "! grep -q 'with sudo: mv' '$OUT'"
check "system squeezelite not migrated: warning says why" grep -q 'Leaving .*asound.conf.* in place' "$OUT"
new_home
FAKE_ACTIVE='squeezelite.service' dry --yes
check "squeezelite migrated this run: asound.conf moved" grep -q 'with sudo: mv .*asound.conf' "$OUT"
new_home
mkdir -p "$H/.config/systemd/user"
cp "$ROOT/systemd/squeezelite.service" "$H/.config/systemd/user/"
FAKE_ACTIVE='squeezelite.service' dry --yes
check "already migrated (user unit): asound.conf moved" grep -q 'with sudo: mv .*asound.conf' "$OUT"
new_home
dry --yes
check "no system squeezelite: asound.conf moved" grep -q 'with sudo: mv .*asound.conf' "$OUT"
rm -f "$TMP/asound.conf"

# ---- restart of a running soloist on re-install
new_home
FAKE_ACTIVE='soloist.service' dry --yes
check "soloist active: restart announced" grep -q 'would run: systemctl --user restart soloist.service' "$OUT"
new_home
dry --yes
check "soloist not active: no explicit restart" bash -c "! grep -q 'restart soloist.service' '$OUT'"
check "soloist not active: enable --now" grep -q 'enable --now soloist.service' "$OUT"

# ---- test-only path variables
new_home
SOLOIST_BIN_DIR="$H/otherbin" dry --yes
check "non-default SOLOIST_BIN_DIR warns" grep -q 'for tests only' "$OUT"
new_home
dry --yes
check "default paths: no such warning" bash -c "! grep -q 'for tests only' '$OUT'"

# ---- unit files
check "soloist.service: SuccessExitStatus=143" grep -qx 'SuccessExitStatus=143' "$ROOT/systemd/soloist.service"
check "soloist.service: RestartPreventExitStatus=10 kept" grep -qx 'RestartPreventExitStatus=10' "$ROOT/systemd/soloist.service"
check "no network-online.target dependency in user units" bash -c "! grep -hE '^(After|Wants|Requires)=.*network-online' '$ROOT'/systemd/*"
check "units explain the missing network-online" grep -q 'network-online.target.*user manager' "$ROOT/systemd/soloist.service"

# ---- config writer
(
    # shellcheck source=../install.sh
    . "$ROOT/install.sh"
    cfg=$TMP/cfgdir/sub/soloist.conf
    name="Bob's 'Den' \$HOME \`x\`"
    key="a'b\$c\`d\\e\"f"
    write_config "$cfg" "$name" "$key"
    mode=$(stat -c %a "$cfg")
    dmode=$(stat -c %a "$TMP/cfgdir/sub")
    [ "$mode" = 600 ] || { echo "FAIL - config mode $mode"; exit 1; }
    [ "$dmode" = 700 ] || { echo "FAIL - config dir mode $dmode"; exit 1; }
    # Read back by letting a separate shell evaluate the lines (test only).
    got=$(bash -c '. "$1"; printf "%s\n%s" "$DEVICE_NAME" "$API_KEY"' _ "$cfg")
    [ "$got" = "$name"$'\n'"$key" ] || { echo "FAIL - config round trip"; exit 1; }
    grep -q "^WS_ADDR='127.0.0.1:9878'" "$cfg" || { echo "FAIL - WS_ADDR"; exit 1; }
    grep -q "^CACHE_MB='500'" "$cfg" || { echo "FAIL - CACHE_MB"; exit 1; }
    echo "ok   - config writer: quoting round trip, modes 600/700"
) || fails=$((fails + 1))

# ---- API key step
# SOLOIST_TTY is test-only: a file whose lines stand in for what is typed.
new_home
KEYVAL='' dry
check "key dry-run exits 0" test $? -eq 0
for u in documentation/soloist/tutorials/getting-started dashboard/soloist 'dashboard$'; do
    check "key dry-run prints URL $u" grep -Eq "https://developer.spotify.com/$u" "$OUT"
done
check "key dry-run mentions Premium" grep -q 'Premium' "$OUT"
check "key dry-run says would ask (hidden)" grep -q '\[dry-run\] would ask for the API key (hidden)' "$OUT"
KEYVAL='SECRET-KEY-123' dry
check "key dry-run: no guidance when key given" bash -c "! grep -q 'Premium' '$OUT'"

keytest() { # arg: typed input (printf format); KT_YES=1 for --yes; sets KT_RC, output in $OUT
    # shellcheck disable=SC2059  # arg is intentionally a printf format
    printf "$1" >"$TMP/tty.txt"
    OUT=$TMP/keyout.txt
    rm -f "$TMP/got.txt"
    (
        # shellcheck source=../install.sh
        . "$ROOT/install.sh"
        # shellcheck disable=SC2034  # read by the sourced install.sh
        ASSUME_YES=${KT_YES:-0}
        # shellcheck disable=SC2034  # read by the sourced install.sh
        SOLOIST_TTY=$TMP/tty.txt
        open_input
        obtain_api_key
        printf '%s' "$API_KEY_VALUE" >"$TMP/got.txt"
    ) >"$OUT" 2>&1 </dev/null
    KT_RC=$?
}
unset SOLOIST_API_KEY
keytest '\n   \n  VALID-KEY-0123456789abcdef \n'
check "empty key then valid key accepted" test $KT_RC -eq 0
check "empty key explained" grep -q 'No key was entered' "$OUT"
check "pasted key is trimmed" test "$(cat "$TMP/got.txt")" = VALID-KEY-0123456789abcdef
check "key never printed" bash -c "! grep -q VALID-KEY '$OUT'"
keytest 'short\nVALID-KEY-0123456789abcdef\n'
check "too short key rejected then valid accepted" bash -c "grep -q 'does not look like a Soloist API key' '$OUT' && test $KT_RC -eq 0"
keytest 'has space inside the key 1234567890\nVALID-KEY-0123456789abcdef\n'
check "key with spaces rejected" grep -q 'does not look like a Soloist API key' "$OUT"
keytest 'a\nb\nc\nVALID-KEY-0123456789abcdef\n'
check "3 failures exit non-zero" test $KT_RC -ne 0
check "3 failures say to re-run" grep -q 'run ./install.sh again' "$OUT"
check "3 failures: 4th line not used" test ! -s "$TMP/got.txt"
KT_YES=1 keytest ''
check "--yes without key exits non-zero" test $KT_RC -ne 0
check "--yes without key prints guidance" grep -q 'dashboard/soloist' "$OUT"
check "--yes without key tells how to re-run" grep -q 'SOLOIST_API_KEY' "$OUT"

# ---- uninstall dry-run
new_home
bash "$ROOT/uninstall.sh" --help >/dev/null 2>&1
check "uninstall --help exits 0" test $? -eq 0
env -i HOME="$H" PATH="$FAKES:$PATH" FAKE_LOG="$FAKE_LOG" bash "$ROOT/uninstall.sh" --purge --dry-run >"$TMP/un.txt" 2>&1
check "uninstall dry-run exits 0" test $? -eq 0
check "uninstall dry-run leaves HOME empty" home_empty
check "uninstall mentions asound undo" grep -q 'asound.conf.pre-soloist-autoupdate' "$TMP/un.txt"

if [ "$fails" -eq 0 ]; then echo "All install tests passed."; else echo "$fails install test(s) failed."; fi
[ "$fails" -eq 0 ]
