#!/usr/bin/env bash
# soloist-autoupdate installer. Run as your normal user (not root).
# Safe to run again: it upgrades in place and keeps your settings.
set -euo pipefail

# This file works in three ways:
#   ./install.sh                       from a checkout of the repository
#   curl -fsSL <raw url>/install.sh | bash
#   curl -fsSL <raw url>/install.sh | bash -s -- --dry-run
# When it is not next to bin/ lib/ systemd/ (for example when piped from curl),
# bootstrap downloads the repository and runs the install.sh from that copy.
# Everything is inside functions and "main" is called on the LAST line, so a
# download that stops half way never runs a half script.

REPO_URL_BASE=https://github.com/txoof/soloist-autoupdate/archive/refs/heads
REPO_DIR=
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -e "${BASH_SOURCE[0]}" ]; then
    REPO_DIR=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
fi

# Print the download address for the chosen branch or tag.
bootstrap_url() {
    local ref=${SOLOIST_AUTOUPDATE_REF:-main}
    case $ref in
        '' | *[!A-Za-z0-9._/-]* | -* | *..*) return 1 ;;
    esac
    printf '%s/%s.tar.gz' "$REPO_URL_BASE" "$ref"
}

# Download the repository and run its install.sh with the same arguments.
bootstrap() {
    local url tmp rc=0 tarball
    url=$(bootstrap_url) || {
        printf 'ERROR: SOLOIST_AUTOUPDATE_REF has characters that are not allowed.\n' >&2
        exit 1
    }
    command -v curl >/dev/null 2>&1 || { printf 'ERROR: curl is needed. Install it: sudo apt-get install -y curl\n' >&2; exit 1; }
    command -v tar >/dev/null 2>&1 || { printf 'ERROR: tar is needed.\n' >&2; exit 1; }
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/soloist-autoupdate.XXXXXX")
    # shellcheck disable=SC2064
    trap "rm -rf -- '$tmp'" EXIT
    tarball=$tmp/repo.tar.gz
    printf 'Downloading %s\n' "$url" >&2
    curl --proto '=https' --tlsv1.2 --fail --silent --show-error --location \
        --output "$tarball" "$url" || {
        printf 'ERROR: download failed.\n' >&2
        exit 1
    }
    mkdir "$tmp/src"
    tar -xzf "$tarball" -C "$tmp/src" --strip-components=1 || {
        printf 'ERROR: could not unpack the download.\n' >&2
        exit 1
    }
    [ -f "$tmp/src/install.sh" ] && [ -d "$tmp/src/bin" ] || {
        printf 'ERROR: the download does not look like soloist-autoupdate.\n' >&2
        exit 1
    }
    # When piped, stdin is the script itself. Give the copy the terminal so
    # that its questions work.
    if [ -z "${SOLOIST_TTY:-}" ] && [ ! -t 0 ] && { : </dev/tty; } 2>/dev/null; then
        bash "$tmp/src/install.sh" "$@" </dev/tty || rc=$?
    else
        bash "$tmp/src/install.sh" "$@" || rc=$?
    fi
    exit "$rc"
}

# True when bin/ lib/ systemd/ sit next to this file.
in_checkout() {
    [ -n "$REPO_DIR" ] && [ -d "$REPO_DIR/bin" ] && [ -d "$REPO_DIR/lib" ] && [ -d "$REPO_DIR/systemd" ]
}

DRY_RUN=0
ASSUME_YES=0
DO_SQUEEZELITE=1

usage() {
    cat <<'EOF'
Usage: ./install.sh [--dry-run] [--yes] [--no-squeezelite] [--help]

  --dry-run         Print every action (including sudo commands). Change nothing.
  --yes             Do not ask questions. Use defaults. The API key must be in
                    the environment variable SOLOIST_API_KEY if no config exists.
  --no-squeezelite  Do not offer to move squeezelite to a user service.
  --help            Show this text.

Environment (all optional):
  SOLOIST_API_KEY      API key (only used when no config file exists yet)
  SOLOIST_DEVICE_NAME  Name shown in the Spotify app (default: "<hostname> Spotify")
  SOLOIST_CONF         Config file (default ~/.config/soloist/soloist.conf)
  SOLOIST_AUTOUPDATE_REF  Branch or tag to download when run from curl (default main)

Test-only (leave unset; the systemd units always use the default paths):
  SOLOIST_AUTOUPDATE_HOME      Where scripts are installed (default ~/.local/share/soloist-autoupdate)
                       (the old name SOLOIST_PI_HOME still works but is deprecated)
  SOLOIST_BIN_DIR      Where links and the soloist binary go (default ~/.local/bin)
EOF
}

say() { printf '%s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
step() { printf '\n== %s ==\n' "$*"; }

is_dry() { [ "$DRY_RUN" -eq 1 ]; }

# Run a command as the user. In dry-run mode only print it.
run() {
    if is_dry; then
        printf '[dry-run] would run:'
        printf ' %q' "$@"
        printf '\n'
        return 0
    fi
    "$@"
}

# Run a command with sudo. Say what it is first. Each call is one command.
run_sudo() {
    if is_dry; then
        printf '[dry-run] would run with sudo:'
        printf ' %q' "$@"
        printf '\n'
        return 0
    fi
    printf 'Running with sudo (you may be asked for your password): '
    printf ' %q' "$@"
    printf '\n'
    sudo "$@"
}

# ---- API key step helpers
KEY_URL_GUIDE=https://developer.spotify.com/documentation/soloist/tutorials/getting-started
KEY_URL_LOGIN=https://developer.spotify.com/dashboard
KEY_URL_KEYPAGE=https://developer.spotify.com/dashboard/soloist
KEY_MAX_TRIES=3
INPUT_OPEN=0

print_key_guidance() {
    cat <<GUIDE

Spotify Soloist needs an API key from Spotify.
You need a Spotify Premium account to create one.

1. Read Spotify's guide (what Soloist is, how to get a key):
   $KEY_URL_GUIDE
2. Log in to Spotify for Developers with your Premium account
   (if you have never used it, logging in creates your developer account):
   $KEY_URL_LOGIN
3. Open the Soloist API key page, accept the terms if asked, and click "Generate":
   $KEY_URL_KEYPAGE
4. Copy the key and paste it below. It will not be shown on screen.

Keep the key private, like a password.

GUIDE
}

# Open the input source on file descriptor 3. Order: SOLOIST_TTY (test-only:
# a file whose lines are the typed answers), the terminal on stdin, /dev/tty
# (works when the script is piped from curl). Returns 1 if none is usable.
open_input() {
    local src=
    if [ -n "${SOLOIST_TTY:-}" ]; then
        src=$SOLOIST_TTY
    elif [ -t 0 ]; then
        src=/dev/stdin
    else
        src=/dev/tty
    fi
    if { exec 3<"$src"; } 2>/dev/null; then INPUT_OPEN=1; return 0; fi
    INPUT_OPEN=0
    return 1
}

# trim_ws VALUE -> prints VALUE without surrounding whitespace and CR.
trim_ws() {
    local v=${1//$'\r'/}
    v=${v#"${v%%[![:space:]]*}"}
    v=${v%"${v##*[![:space:]]}"}
    printf '%s' "$v"
}

# obtain_api_key: sets API_KEY_VALUE. Never echoes the key, never puts it on a
# command line. Needs open_input to have succeeded unless SOLOIST_API_KEY is set.
obtain_api_key() {
    API_KEY_VALUE=$(trim_ws "${SOLOIST_API_KEY:-}")
    [ -z "$API_KEY_VALUE" ] || return 0
    print_key_guidance
    [ "$ASSUME_YES" -ne 1 ] || die "no API key. Re-run with SOLOIST_API_KEY set (SOLOIST_API_KEY=... ./install.sh --yes), or run without --yes to be asked."
    [ "$INPUT_OPEN" -eq 1 ] || die "no terminal to ask for the API key. Run the installer in a terminal, or set SOLOIST_API_KEY."
    local tries=0 entered
    while [ "$tries" -lt "$KEY_MAX_TRIES" ]; do
        tries=$((tries + 1))
        printf 'API key: ' >&2
        entered=
        read -rs -u 3 entered || true
        printf '\n' >&2
        entered=$(trim_ws "$entered")
        if [ -z "$entered" ]; then
            printf 'No key was entered. Paste the key from step 3 and press Enter.\n' >&2
        elif [ "${#entered}" -lt 16 ] || [[ $entered == *[[:space:]]* ]]; then
            printf 'That does not look like a Soloist API key. It has no spaces and is longer than 16 characters. Try again.\n' >&2
        else
            API_KEY_VALUE=$entered
            return 0
        fi
    done
    die "no valid API key after $KEY_MAX_TRIES tries. Nothing else is lost: run ./install.sh again whenever you have the key."
}

# ask_yn "question" default(y|n) -> returns 0 for yes
ask_yn() {
    local question=$1 default=${2:-y} reply hint
    if [ "$default" = y ]; then hint='[Y/n]'; else hint='[y/N]'; fi
    if [ "$ASSUME_YES" -eq 1 ] || is_dry; then
        [ "$default" = y ]
        return
    fi
    read -r -p "$question $hint " reply || reply=
    reply=${reply:-$default}
    case $reply in [yY]*) return 0 ;; *) return 1 ;; esac
}

# Write the config file. Values are single-quoted; ' becomes '\''.
# Usage: write_config PATH NAME KEY
write_config() {
    local path=$1 name=$2 key=$3 dir tmp
    local q_name q_key
    [ -n "$name" ] || die "device name is empty"
    [ -n "$key" ] || die "API key is empty"
    q_name=${name//\'/\'\\\'\'}
    q_key=${key//\'/\'\\\'\'}
    dir=$(dirname "$path")
    (
        umask 077
        mkdir -p "$dir"
        tmp=$(mktemp "$dir/.soloist.conf.XXXXXX")
        {
            printf '%s\n' '# soloist-autoupdate settings. Keep this file private (mode 600).'
            printf '%s\n' '# Do not share it: it holds your API key.'
            printf "DEVICE_NAME='%s'\n" "$q_name"
            printf "API_KEY='%s'\n" "$q_key"
            printf '%s\n' '# Leave blank to use the soloist default volume.'
            printf "INITIAL_VOLUME=''\n"
            printf '%s\n' '# Leave blank to use the default PipeWire output.'
            printf "PIPEWIRE_DEVICE=''\n"
            printf "WS_ADDR='127.0.0.1:9878'\n"
            printf "CACHE_MB='500'\n"
        } >"$tmp"
        chmod 600 "$tmp"
        mv -f "$tmp" "$path"
    )
}

pkg_installed() {
    local st
    st=$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null || true)
    case $st in *"install ok installed"*) return 0 ;; *) return 1 ;; esac
}

# Print "ID<TAB>NAME" of the first PipeWire audio sink that mentions hifiberry.
find_hifiberry_sink() {
    command -v pw-dump >/dev/null 2>&1 || return 0
    pw-dump 2>/dev/null | python3 -I -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for obj in data:
    if obj.get("type") != "PipeWire:Interface:Node":
        continue
    props = (obj.get("info") or {}).get("props") or {}
    if props.get("media.class") != "Audio/Sink":
        continue
    if any("hifiberry" in str(v).lower() for v in props.values()):
        print("%s\t%s" % (obj.get("id"), props.get("node.name", "")))
        break
' || true
}

system_unit_active_or_enabled() { # system unit name
    systemctl is-active --quiet "$1" 2>/dev/null || systemctl is-enabled --quiet "$1" 2>/dev/null
}

system_unit_exists() {
    local out
    out=$(systemctl list-unit-files "$1" --no-legend 2>/dev/null || true)
    case $out in *"$1"*) return 0 ;; *) return 1 ;; esac
}

parse_args() {
    while [ $# -gt 0 ]; do
        case $1 in
            --dry-run) DRY_RUN=1 ;;
            --yes | -y) ASSUME_YES=1 ;;
            --no-squeezelite) DO_SQUEEZELITE=0 ;;
            --help | -h) usage; exit 0 ;;
            *) usage >&2; printf 'Unknown option: %s\n' "$1" >&2; exit 2 ;;
        esac
        shift
    done
}

# ---- migration from the old name (soloist-pi)
# Old links and unit files are fixed before the old directory is deleted.
# Safe to run again: with no old directory it does nothing.
migrate_old_install() {
    [ -d "$OLD_HOME" ] && [ "$OLD_HOME" != "$PI_HOME" ] || return 0
    step "Moving from the old name (soloist-pi)"
    local link target base u
    # Links in BIN_DIR that point into the old directory.
    if [ -d "$BIN_DIR" ]; then
        for link in "$BIN_DIR"/*; do
            [ -L "$link" ] || continue
            target=$(readlink "$link")
            case $target in "$OLD_HOME"/*) ;; *) continue ;; esac
            base=$(basename "$target")
            if [ -e "$PI_HOME/bin/$base" ] || is_dry; then
                say "Link $link now points to the new location."
                run ln -sfn "$PI_HOME/bin/$base" "$link"
            else
                say "Removing the old link $link (no such command any more)."
                run rm -f -- "$link"
            fi
        done
    fi
    # Unit files that still mention the old directory. The new unit files were
    # copied above, so this only catches units that are not part of the repository.
    for u in "$UNIT_DIR"/*; do
        [ -f "$u" ] || continue
        if grep -q "soloist-pi/" "$u" 2>/dev/null; then
            say "Fixing the paths in $u."
            run sed -i 's#\.local/share/soloist-pi/#.local/share/soloist-autoupdate/#g' "$u"
        fi
    done
    run systemctl --user daemon-reload
    # The old directory is removed by remove_old_install after the restart.
    OLD_INSTALL_PENDING=1
}

remove_old_install() {
    [ "${OLD_INSTALL_PENDING:-0}" -eq 1 ] || return 0
    say "Removing the old directory $OLD_HOME."
    case $OLD_HOME in '' | / | "$HOME_DIR" | "$HOME_DIR/") die "refusing to delete '$OLD_HOME'" ;; esac
    run rm -rf -- "$OLD_HOME"
}

main() {
    # --help is answered even when piped; everything else needs the repository.
    if ! in_checkout; then
        case " $* " in
            *" --help "* | *" -h "*) ;;
            *) bootstrap "$@" ;;
        esac
    fi
    parse_args "$@"

    [ "$(id -u)" -ne 0 ] || die "do not run this as root. Run it as your normal user. It asks for sudo when needed."

    HOME_DIR=${HOME:?HOME is not set}
    if [ -z "${SOLOIST_AUTOUPDATE_HOME:-}" ] && [ -n "${SOLOIST_PI_HOME:-}" ]; then
        warn "SOLOIST_PI_HOME is deprecated. Use SOLOIST_AUTOUPDATE_HOME."
    fi
    PI_HOME=${SOLOIST_AUTOUPDATE_HOME:-${SOLOIST_PI_HOME:-$HOME_DIR/.local/share/soloist-autoupdate}}
    OLD_HOME=$HOME_DIR/.local/share/soloist-pi # install dir before the rename
    CONF=${SOLOIST_CONF:-$HOME_DIR/.config/soloist/soloist.conf}
    BIN_DIR=${SOLOIST_BIN_DIR:-$HOME_DIR/.local/bin}
    # SOLOIST_AUTOUPDATE_HOME and SOLOIST_BIN_DIR exist for the tests. The systemd
    # unit files use fixed %h/... paths, so other values would break them.
    if [ "$PI_HOME" != "$HOME_DIR/.local/share/soloist-autoupdate" ] || [ "$BIN_DIR" != "$HOME_DIR/.local/bin" ]; then
        warn "SOLOIST_AUTOUPDATE_HOME / SOLOIST_BIN_DIR are for tests only. The systemd units use the default paths (%h/.local/share/soloist-autoupdate and %h/.local/bin/soloist), so they will not find files in $PI_HOME or $BIN_DIR."
    fi
    UNIT_DIR=$HOME_DIR/.config/systemd/user
    PW_DROPIN_DIR=$HOME_DIR/.config/pipewire/pipewire.conf.d
    ASOUND_CONF=${SOLOIST_ASOUND_CONF:-/etc/asound.conf}
    ME=$(id -un)

    if is_dry; then
        say "DRY RUN: nothing will be changed. Lines starting with [dry-run] show what would happen."
    fi

    # ---- 1. checks
    step "Checking this system"
    if [ "${SOLOIST_INSTALL_SKIP_CHECKS:-0}" != 1 ]; then
        if [ ! -r /etc/debian_version ]; then
            die "this installer supports Debian-based systems (Raspberry Pi OS, Debian, Ubuntu) only."
        fi
        [ -d /run/systemd/system ] || die "systemd is not running. soloist-autoupdate needs systemd."
    fi
    case $(uname -m) in
        aarch64 | armv7l | x86_64) say "CPU type: $(uname -m)" ;;
        *) die "unsupported CPU type: $(uname -m)" ;;
    esac
    command -v sudo >/dev/null 2>&1 || die "sudo is needed but not found."

    # Make "systemctl --user" work when run over ssh.
    if [ -z "${XDG_RUNTIME_DIR:-}" ] && [ -d "/run/user/$(id -u)" ]; then
        XDG_RUNTIME_DIR=/run/user/$(id -u)
        export XDG_RUNTIME_DIR
    fi

    # ---- 2. packages
    step "Packages"
    local pkgs=(pipewire wireplumber pipewire-alsa pipewire-pulse curl python3) missing=() p
    for p in "${pkgs[@]}"; do
        pkg_installed "$p" || missing+=("$p")
    done
    if [ ${#missing[@]} -eq 0 ]; then
        say "All needed packages are already installed."
    else
        say "Missing packages: ${missing[*]}"
        run_sudo apt-get install -y "${missing[@]}"
    fi

    # ---- 3. linger
    step "Start at boot (linger)"
    if [ "$(loginctl show-user "$ME" -p Linger --value 2>/dev/null || true)" = yes ]; then
        say "Linger is already on for $ME."
    else
        say "Turning on linger so your services start at boot without a login."
        run_sudo loginctl enable-linger "$ME"
    fi

    # ---- 4. audio stack
    step "Audio (PipeWire)"
    # /etc/asound.conf is dealt with after the squeezelite step below: moving
    # it would silence a system squeezelite that still uses it.

    local dropin_src=$REPO_DIR/config/pipewire/10-allowed-rates.conf
    local dropin_dst=$PW_DROPIN_DIR/10-allowed-rates.conf dropin_changed=0
    if [ ! -f "$dropin_src" ]; then
        warn "missing $dropin_src. Skipping the sample-rate setting."
    elif [ -f "$dropin_dst" ] && cmp -s "$dropin_src" "$dropin_dst"; then
        say "Sample-rate setting is already in place."
    else
        say "Installing the sample-rate setting (lets the DAC use the music's own rate)."
        run mkdir -p "$PW_DROPIN_DIR"
        run cp "$dropin_src" "$dropin_dst"
        dropin_changed=1
    fi

    if is_dry || ! systemctl --user is-active --quiet pipewire 2>/dev/null; then
        run systemctl --user enable --now pipewire.service wireplumber.service pipewire-pulse.service
    fi
    if [ "$dropin_changed" -eq 1 ]; then
        say "Restarting PipeWire to load the new setting."
        run systemctl --user restart pipewire.service wireplumber.service pipewire-pulse.service
    fi

    local sink sink_id sink_name tries=0
    sink=$(find_hifiberry_sink)
    while [ -z "$sink" ] && ! is_dry && [ "$tries" -lt 5 ]; do
        sleep 1
        tries=$((tries + 1))
        sink=$(find_hifiberry_sink)
    done
    if [ -n "$sink" ]; then
        sink_id=${sink%%$'\t'*}
        sink_name=${sink#*$'\t'}
        say "Found HiFiBerry output: $sink_name (id $sink_id). Making it the default."
        run wpctl set-default "$sink_id"
        run wpctl set-volume "$sink_id" 1.0
    else
        say "No HiFiBerry output found in PipeWire. Keeping PipeWire's default output."
        if command -v wpctl >/dev/null 2>&1; then
            local desc
            desc=$(wpctl inspect @DEFAULT_AUDIO_SINK@ 2>/dev/null | sed -n 's/.*node.description = "\(.*\)"/\1/p' | head -n 1 || true)
            say "Current default output: ${desc:-unknown}"
        fi
    fi
    say "The DAC's hardware volume (ALSA mixer \"Digital\") was left as it is."
    say "To change it: run alsamixer, press F6, pick the sound card, set \"Digital\"."

    # ---- other Spotify Connect players
    step "Other Spotify Connect players"
    local svc found_other=0
    for svc in librespot raspotify spotifyd; do
        if systemctl is-active --quiet "$svc.service" 2>/dev/null; then
            found_other=1
            warn "$svc is running. Only one Spotify Connect player should run at a time."
            if [ "$ASSUME_YES" -eq 1 ]; then
                say "Not stopping it automatically with --yes. To stop it: sudo systemctl stop $svc && sudo systemctl disable $svc"
            elif ask_yn "Stop and disable $svc?" y; then
                run_sudo systemctl stop "$svc.service"
                run_sudo systemctl disable "$svc.service"
            fi
        fi
        if systemctl --user is-active --quiet "$svc.service" 2>/dev/null; then
            found_other=1
            warn "$svc is running as a user service."
            if [ "$ASSUME_YES" -ne 1 ] && ask_yn "Stop and disable the user service $svc?" y; then
                run systemctl --user disable --now "$svc.service"
            fi
        fi
    done
    [ "$found_other" -eq 1 ] || say "None running."

    # ---- squeezelite
    local sq_restart=0
    step "squeezelite"
    local sq_src=$REPO_DIR/systemd/squeezelite.service
    if [ "$DO_SQUEEZELITE" -ne 1 ]; then
        say "Skipped (--no-squeezelite)."
    elif [ ! -f "$sq_src" ]; then
        warn "missing $sq_src. Skipping squeezelite."
    elif [ -f "$UNIT_DIR/squeezelite.service" ]; then
        say "squeezelite already runs as a user service."
        if ! cmp -s "$sq_src" "$UNIT_DIR/squeezelite.service"; then
            say "Updating its unit file."
            run cp "$sq_src" "$UNIT_DIR/squeezelite.service"
            sq_restart=1
        fi
        if system_unit_exists squeezelite.service && system_unit_active_or_enabled squeezelite.service; then
            warn "The system squeezelite service is still active or enabled. Both would fight for the player name."
            say "To stop it: sudo systemctl stop squeezelite && sudo systemctl disable squeezelite"
        fi
    elif system_unit_exists squeezelite.service && system_unit_active_or_enabled squeezelite.service; then
        say "A system squeezelite service exists. It cannot use PipeWire (PipeWire belongs to your user)."
        say "Moving it to a user service. The player name stays the same (hostname)."
        if ask_yn "Move squeezelite to a user service?" y; then
            # The system service is an init script on some systems:
            # "disable" does not stop it, so stop it separately.
            run_sudo systemctl stop squeezelite
            run_sudo systemctl disable squeezelite
            run mkdir -p "$UNIT_DIR"
            run cp "$sq_src" "$UNIT_DIR/squeezelite.service"
            sq_restart=2
            say "To undo: systemctl --user disable --now squeezelite; sudo systemctl enable --now squeezelite"
        else
            say "Left squeezelite as it is."
        fi
    else
        say "No active system squeezelite service. Nothing to move."
    fi

    # ---- /etc/asound.conf (needs the squeezelite decision from above)
    step "ALSA config (/etc/asound.conf)"
    local sq_system_exists=0 sq_user_unit=0
    system_unit_exists squeezelite.service && sq_system_exists=1
    [ -f "$UNIT_DIR/squeezelite.service" ] && sq_user_unit=1
    if [ ! -e "$ASOUND_CONF" ]; then
        say "No $ASOUND_CONF: ALSA already goes to PipeWire."
        if [ -e "$ASOUND_CONF.pre-soloist-pi" ] && [ ! -e "$ASOUND_CONF.pre-soloist-autoupdate" ]; then
            say "Already done earlier (backup: $ASOUND_CONF.pre-soloist-pi). Left as it is."
        fi
    elif [ "$sq_restart" -ne 0 ] || [ "$sq_user_unit" -eq 1 ] || [ "$sq_system_exists" -eq 0 ]; then
        say "$ASOUND_CONF sends ALSA audio to the old mixer instead of PipeWire. Moving it aside."
        # ".pre-soloist-pi" is the backup name used before the rename.
        if [ -e "$ASOUND_CONF.pre-soloist-autoupdate" ] || [ -e "$ASOUND_CONF.pre-soloist-pi" ]; then
            local alt
            alt="$ASOUND_CONF.pre-soloist-autoupdate.$(date +%Y%m%d%H%M%S)"
            say "A backup already exists. Using $alt instead."
            run_sudo mv "$ASOUND_CONF" "$alt"
        else
            run_sudo mv "$ASOUND_CONF" "$ASOUND_CONF.pre-soloist-autoupdate"
        fi
        say "To undo: sudo mv $ASOUND_CONF.pre-soloist-autoupdate $ASOUND_CONF"
    else
        warn "Leaving $ASOUND_CONF in place: the system squeezelite service still uses it and was not moved to a user service."
        say "Soloist plays through PipeWire directly and does not need it. To move it aside later, run ./install.sh again and accept the squeezelite move."
    fi

    # ---- 5. config
    step "Config"
    if [ -f "$CONF" ]; then
        say "Config already exists: $CONF (not changed)."
    else
        local dev_name api_key default_name
        default_name=${SOLOIST_DEVICE_NAME:-"$(hostname -s) Spotify"}
        dev_name=$default_name
        api_key=
        if is_dry; then
            say "[dry-run] would ask for the device name (default \"$default_name\")."
            if [ -z "$(trim_ws "${SOLOIST_API_KEY:-}")" ]; then
                print_key_guidance
                say "[dry-run] would ask for the API key (hidden)"
            fi
            say "[dry-run] would write $CONF with mode 600."
        else
            if [ "$ASSUME_YES" -ne 1 ]; then
                if open_input; then
                    printf 'Name shown in the Spotify app [%s]: ' "$default_name" >&2
                    read -r -u 3 dev_name || dev_name=
                    dev_name=${dev_name:-$default_name}
                elif [ -z "$(trim_ws "${SOLOIST_API_KEY:-}")" ]; then
                    die "no terminal to ask questions on. Run in a terminal, or use --yes and set SOLOIST_API_KEY."
                fi
            fi
            obtain_api_key
            api_key=$API_KEY_VALUE
            API_KEY_VALUE=
            exec 3<&- 2>/dev/null || true
            write_config "$CONF" "$dev_name" "$api_key"
            api_key=
            say "Wrote $CONF (mode 600)."
        fi
    fi

    # ---- 6. install files
    step "Installing scripts and services"
    local d f base
    for d in bin lib; do
        if [ -d "$REPO_DIR/$d" ]; then
            run mkdir -p "$PI_HOME/$d"
            run cp -a "$REPO_DIR/$d/." "$PI_HOME/$d/"
        else
            warn "no $REPO_DIR/$d directory."
        fi
    done
    run mkdir -p "$BIN_DIR"
    if [ -d "$REPO_DIR/bin" ]; then
        for f in "$REPO_DIR"/bin/*; do
            [ -e "$f" ] || continue
            base=$(basename "$f")
            run ln -sfn "$PI_HOME/bin/$base" "$BIN_DIR/$base"
        done
    fi
    run mkdir -p "$UNIT_DIR"
    if [ -d "$REPO_DIR/systemd" ]; then
        for f in "$REPO_DIR"/systemd/*.service "$REPO_DIR"/systemd/*.timer "$REPO_DIR"/systemd/*.path; do
            [ -e "$f" ] || continue
            base=$(basename "$f")
            [ "$base" != squeezelite.service ] || continue # handled above
            run cp "$f" "$UNIT_DIR/$base"
        done
    fi
    migrate_old_install
    run systemctl --user daemon-reload

    if [ "$sq_restart" -ne 0 ]; then
        run systemctl --user enable --now squeezelite.service
        if [ "$sq_restart" -eq 1 ]; then
            run systemctl --user restart squeezelite.service
        fi
    fi

    step "Downloading soloist"
    if ! run "$PI_HOME/bin/soloist-fetch" --no-restart; then
        warn "could not download soloist now. The updater will try again. To retry: soloist-ctl update"
    fi

    step "Starting services"
    # Re-running the installer is an explicit action: a short interruption is
    # fine, and a restart is the only way new scripts and a new build take
    # effect in a running service. If it is not running, enable --now starts it.
    if systemctl --user is-active --quiet soloist.service 2>/dev/null; then
        say "Restarting soloist so the new scripts and build take effect."
        run systemctl --user restart soloist.service
    fi
    run systemctl --user enable --now soloist.service soloist-update.timer soloist-update.path
    remove_old_install

    # ---- PATH
    case ":$PATH:" in
        *":$BIN_DIR:"*) ;;
        *)
            warn "$BIN_DIR is not in your PATH, so the commands soloist-ctl and soloist-nowplaying are not found."
            say "Add this line to ~/.profile, then log in again:"
            say "  export PATH=\"$BIN_DIR:\$PATH\""
            ;;
    esac

    # ---- 7. done
    local final_name=
    if [ -f "$CONF" ]; then
        final_name=$(sed -n "s/^DEVICE_NAME='\(.*\)'\$/\1/p" "$CONF" | head -n 1 | sed "s/'\\\\''/'/g")
    fi
    if [ -z "$final_name" ]; then
        final_name=${SOLOIST_DEVICE_NAME:-"$(hostname -s) Spotify"}
    fi
    step "Done"
    if is_dry; then
        say "Dry run finished. Nothing was changed."
    fi
    say "Open Spotify on your phone and pick \"$final_name\" from the device list."
    say "Check the service:   soloist-ctl status"
    say "See what is playing: soloist-nowplaying"
}

# Run main when executed (also when piped to bash, where BASH_SOURCE is empty).
# Do not run it when this file is sourced by the tests.
if [ -z "${BASH_SOURCE[0]:-}" ] || [ "${BASH_SOURCE[0]}" = "$0" ]; then
    main "$@"
fi
