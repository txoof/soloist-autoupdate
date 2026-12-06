#!/usr/bin/env bash
# soloist-autoupdate uninstaller. Run as your normal user.
# Removes services, scripts and links. Keeps your config unless --purge.
set -euo pipefail

DRY_RUN=0
PURGE=0
ASSUME_YES=0

usage() {
    cat <<'EOT'
Usage: ./uninstall.sh [--purge] [--yes] [--dry-run] [--help]

  --purge    Also delete the config (with your API key), the soloist program,
             its data and its cache.
  --yes      Do not ask for confirmation.
  --dry-run  Print what would be done. Change nothing.
  --help     Show this text.

It does not remove apt packages and does not undo the audio changes.
It prints how to do that at the end.
EOT
}

say() { printf '%s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

run() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '[dry-run] would run:'
        printf ' %q' "$@"
        printf '\n'
        return 0
    fi
    "$@"
}

# Refuse to delete empty paths, "/" or the home directory itself.
safe_rm_rf() {
    local p=$1
    case $p in
        '' | / | "$HOME" | "$HOME/") die "refusing to delete '$p'" ;;
    esac
    [ -e "$p" ] || [ -L "$p" ] || return 0
    run rm -rf -- "$p"
}

while [ $# -gt 0 ]; do
    case $1 in
        --purge) PURGE=1 ;;
        --yes | -y) ASSUME_YES=1 ;;
        --dry-run) DRY_RUN=1 ;;
        --help | -h) usage; exit 0 ;;
        *) usage >&2; printf 'Unknown option: %s\n' "$1" >&2; exit 2 ;;
    esac
    shift
done

[ "$(id -u)" -ne 0 ] || die "do not run this as root. Run it as your normal user."
HOME_DIR=${HOME:?HOME is not set}
PI_HOME=${SOLOIST_AUTOUPDATE_HOME:-${SOLOIST_PI_HOME:-$HOME_DIR/.local/share/soloist-autoupdate}} # SOLOIST_PI_HOME: deprecated name
OLD_HOME=$HOME_DIR/.local/share/soloist-pi # name used before the rename
CONF=${SOLOIST_CONF:-$HOME_DIR/.config/soloist/soloist.conf}
BIN_DIR=${SOLOIST_BIN_DIR:-$HOME_DIR/.local/bin}
DATA_DIR=${SOLOIST_DATA_DIR:-$HOME_DIR/.local/share/soloist}
CACHE_DIR=${SOLOIST_CACHE_DIR:-$HOME_DIR/.cache/soloist}
UNIT_DIR=$HOME_DIR/.config/systemd/user

if [ -z "${XDG_RUNTIME_DIR:-}" ] && [ -d "/run/user/$(id -u)" ]; then
    XDG_RUNTIME_DIR=/run/user/$(id -u)
    export XDG_RUNTIME_DIR
fi

[ "$DRY_RUN" -eq 0 ] || say "DRY RUN: nothing will be changed."

if [ "$PURGE" -eq 1 ] && [ "$ASSUME_YES" -eq 0 ] && [ "$DRY_RUN" -eq 0 ]; then
    say "--purge will delete: $CONF, $BIN_DIR/soloist, $BIN_DIR/soloist.prev, $DATA_DIR, $CACHE_DIR"
    read -r -p "Continue? [y/N] " reply || reply=
    case $reply in [yY]*) ;; *) say "Cancelled."; exit 1 ;; esac
fi

say "Stopping and disabling services."
for u in soloist-update.path soloist-update.timer soloist-update.service soloist.service; do
    if [ -e "$UNIT_DIR/$u" ]; then
        run systemctl --user disable --now "$u" || say "  (could not disable $u; continuing)"
    fi
done

say "Removing unit files."
for u in soloist.service soloist-update.service soloist-update.timer soloist-update.path; do
    [ -e "$UNIT_DIR/$u" ] && run rm -f -- "$UNIT_DIR/$u"
done
run systemctl --user daemon-reload

say "Removing links in $BIN_DIR."
for h in "$PI_HOME" "$OLD_HOME"; do
    [ -d "$h/bin" ] || continue
    for f in "$h"/bin/*; do
        [ -e "$f" ] || continue
        link=$BIN_DIR/$(basename "$f")
        # Only remove links that point into our install directory.
        if [ -L "$link" ] && [ "$(readlink "$link")" = "$h/bin/$(basename "$f")" ]; then
            run rm -f -- "$link"
        fi
    done
done

say "Removing $PI_HOME."
safe_rm_rf "$PI_HOME"
if [ -e "$OLD_HOME" ]; then
    say "Removing $OLD_HOME (from before the rename)."
    safe_rm_rf "$OLD_HOME"
fi

if [ "$PURGE" -eq 1 ]; then
    say "Purging config, program, data and cache."
    safe_rm_rf "$CONF"
    [ -d "$(dirname "$CONF")" ] && run rmdir --ignore-fail-on-non-empty "$(dirname "$CONF")"
    safe_rm_rf "$BIN_DIR/soloist"
    safe_rm_rf "$BIN_DIR/soloist.prev"
    safe_rm_rf "$DATA_DIR"
    safe_rm_rf "$CACHE_DIR"
else
    say "Kept: $CONF, $BIN_DIR/soloist, $DATA_DIR, $CACHE_DIR (use --purge to delete them)."
fi

cat <<EOT

Not changed (do these by hand if you want):
  - squeezelite user service. To remove it and go back to the system one:
      systemctl --user disable --now squeezelite
      rm ~/.config/systemd/user/squeezelite.service
      sudo systemctl enable --now squeezelite
  - ALSA file moved aside by the installer:
      sudo mv /etc/asound.conf.pre-soloist-autoupdate /etc/asound.conf
    (or /etc/asound.conf.pre-soloist-pi if it was made by an older version)
  - PipeWire sample-rate setting:
      rm ~/.config/pipewire/pipewire.conf.d/10-allowed-rates.conf
  - Linger (start at boot): sudo loginctl disable-linger \$USER
  - Packages: sudo apt-get remove pipewire-alsa pipewire-pulse
EOT
