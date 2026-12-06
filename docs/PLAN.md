# soloist-autoupdate — build plan

Goal: one-command install of Spotify Soloist (Spotify Connect) on a Raspberry Pi with a HiFiBerry card,
kept up to date in the background, with a local way to read now-playing info.
Based on HifiBerry's MIT-licensed `hifiberry/soloist-wrapper` (keep their copyright notice).
Background research: RESEARCH.md.

## Facts this plan relies on
- Soloist plays through PipeWire or PulseAudio only (not plain ALSA). Tested by Spotify on Debian 13 Pi OS.
- Flags: `-n` name, `-k` api key (flag only), `-D` data dir, `-C` cache dir, `-z` cache MB, `-d` PipeWire node,
  `-i` initial volume, `-w ADDR:PORT` WebSocket, `-p` pair, `-V` version. Exit 10 = build expired, 1 = general failure.
- Build URL: https://soloist-builds.spotifycdn.com/soloist_release_{arm64,arm32,x86_64}.tar.gz . Must not be redistributed:
  each Pi downloads its own copy.
- `--version` output looks like: `soloist 1.3.7.382 build 1787148122 (20260819) (gb24005ef46) (linux/aarch64)`.
- PipeWire runs per user, so soloist and the updater run as systemd *user* services, with "linger" turned on
  so they start at boot without anyone logging in (`loginctl enable-linger`).

## Install experience
```
git clone https://github.com/txoof/soloist-autoupdate && cd soloist-autoupdate && ./install.sh
```
- Run as the normal user (not root). Uses sudo only for: apt packages, linger.
- Re-running `install.sh` after `git pull` upgrades in place. It never asks again for settings it already has.
- `./uninstall.sh` removes services and scripts; keeps config unless `--purge`.

## Repo layout
```
install.sh  uninstall.sh  README.md  LICENSE (MIT, ours + HifiBerry notice)  docs/PLAN.md  docs/RESEARCH.md
bin/start-soloist        # reads config, runs soloist; writes expiry flag on exit 10
bin/soloist-fetch        # download, check, swap in, keep previous, restart, roll back if needed
bin/soloist-update       # daily: decide whether a fetch is needed; apply pending restart when idle
bin/soloist-nowplaying   # print now-playing JSON (one-shot or --follow) from the WebSocket
bin/soloist-ctl          # tiny helper: status | pair | update | logs | restart
lib/soloist-ws.py        # shared WebSocket helper (python3-websockets)
systemd/soloist.service  soloist-update.service  soloist-update.timer  soloist-update.path
config/soloist.conf.example
tests/                   # shell tests with a fake soloist binary and a fake download server (file:// URL)
```
Installed to: scripts in `~/.local/share/soloist-autoupdate/bin` (symlinked into `~/.local/bin`), units in
`~/.config/systemd/user/`, config `~/.config/soloist/soloist.conf` (mode 600), binary `~/.local/bin/soloist`,
data `~/.local/share/soloist`, cache `~/.cache/soloist`.

## install.sh steps
1. Checks: not root; Debian-based; arch is aarch64/armv7l/x86_64; systemd present.
2. `sudo apt-get install -y pipewire wireplumber pipewire-alsa pipewire-pulse curl avahi-daemon python3` and set up
   the audio stack as in "Audio stack" below (skip steps already done).
3. `sudo loginctl enable-linger $USER`.
4. Sound card: find the HiFiBerry PipeWire sink and make it the default (`wpctl set-default`); if no HiFiBerry,
   keep PipeWire's default and say so. Warn if `librespot`/`raspotify`/`spotifyd` services are active and offer to
   stop + disable them (only one Spotify Connect player should run).
5. Config: if missing, ask for device name (default: hostname) and API key (hidden input); write
   `soloist.conf` with mode 600. Keys: `DEVICE_NAME`, `API_KEY`, `INITIAL_VOLUME` (blank = soloist default),
   `PIPEWIRE_DEVICE` (blank = default sink), `WS_ADDR=127.0.0.1:9878`, `CACHE_MB=500`.
6. Copy scripts and units, `systemctl --user daemon-reload`, run `soloist-fetch` once,
   enable+start `soloist.service`, `soloist-update.timer`, `soloist-update.path`.
7. Print: "Open Spotify on your phone, pick <name> from the device list." and how to check status.

## Updater rules (HifiBerry design + improvements)
Kept from HifiBerry: HTTPS-only curl with timeouts; flock lock; staging file; `--version` smoke test;
build date parsed from `--version` (fallback = install date, shorter threshold); refresh at 60 days (30 for
fallback); daily timer with `RandomizedDelaySec=4h`, `Persistent=true`; expiry flag + path unit
(`TriggerLimitBurst=3` per hour); flag cleared only on successful fetch; exit-code meanings 2/3/4/5/6;
reset-failed before restart.

Improvements:
1. **Keep the previous build** as `~/.local/bin/soloist.prev` and **roll back**: after restarting with a new build,
   wait ~30 s; if the service is not active (and the old build is not itself expired), restore `.prev`, restart,
   log loudly, exit non-zero.
2. **Extra download checks** before swapping: archive has exactly one `soloist` regular file; it is an ELF file
   for this CPU (check ELF header bytes); `--version` runs; build date is not older than the installed one;
   build is not already 90+ days old.
3. **Don't cut a song off**: a routine (not expired) update installs the new file but only restarts soloist
   when the WebSocket says it is not `playing`. Otherwise it leaves a `restart-pending` flag; the timer
   (runs every 6 h too, `OnUnitActiveSec=6h`) retries. Forced restart if the running build is within 7 days
   of expiry. Expired / not-running cases restart at once.
4. Plain config file instead of HifiBerry's config server. Key passed only on the command line (soloist has
   no other way), file kept at mode 600.
5. Paths are relative to the user's home, no hard-coded `/usr/bin`.

## Audio stack (decided after testing on this Pi, see docs/TESTPLAN.md results)
Everything goes through PipeWire (tested 2026-12-06):
- install packages: pipewire wireplumber pipewire-alsa pipewire-pulse (pulseaudio-utils optional, for pactl).
  No Bluetooth (user decision): do not install libspa-0.2-bluetooth.
- move /etc/asound.conf aside (back it up) so ALSA "default" goes to PipeWire.
- drop-in ~/.config/pipewire/pipewire.conf.d/10-allowed-rates.conf (44100..192000) so the DAC runs at the music's rate.
- PipeWire sink volume 1.0; DAC "Digital" mixer is the house volume (installer leaves it as is).
- optional: migrate squeezelite to a user service with `-o pipewire` (stop + disable the system one: it is an
  init-script service, so `disable --now` does not stop it — stop it separately).
- Players play at the same time (mixed). Optional later: pause the other player when one starts.

## (superseded) Sharing the card with other players
- This Pi: HiFiBerry DAC+ is ALSA card 0. squeezelite opens `sysdefault:CARD=sndrpihifiberry` directly and
  releases it after 10 s idle (`-C 10`). `/etc/asound.conf` defines a dmix "default" at 192 kHz.
- PipeWire must also release the card when idle (WirePlumber's suspend-on-idle; set
  `session.suspend-timeout-seconds = 3` for the HiFiBerry node via a WirePlumber config drop-in) so the players take turns.
- Let PipeWire play 44.1 kHz without resampling: user drop-in `default.clock.allowed-rates = [ 44100 48000 88200 96000 ]`.
- Install leaves /etc/asound.conf and other players untouched.

## Volume
Soloist's volume is software volume and follows the Spotify app slider. The installer leaves the DAC's
hardware mixer as it is (prints how to set it with `alsamixer`). `INITIAL_VOLUME` optional.

## Now-playing (phase 1)
`soloist-nowplaying` connects to `ws://127.0.0.1:9878`, sends `get_state`, prints flat JSON:
`{status, track, artists, album, artwork_url, duration_ms, position_ms, volume, uri}`.
`--follow` prints one JSON line per change. Later phase: optional small HTTP endpoint or display.
WebSocket bound to 127.0.0.1 only (it has no password).

## Testing
- Unit tests in `tests/` run without network or real soloist (fake binary prints a chosen `--version`
  and exit code; download URL overridable via `SOLOIST_BASE_URL` for tests only, file:// allowed only then).
- `shellcheck` on all scripts.
- Real test on this Pi (user does it, needs API key): install, pair from phone, play, check
  `soloist-nowplaying`, force an update (`soloist-ctl update --force`), check rollback by planting a broken build.

## Work split
Haiku: research, running tests/scripts. Sonnet: writing the code. Opus: plan and review.

## Interfaces (binding for all code — agents build in parallel against this)
Changes vs. sections above: no `avahi-daemon` (soloist does its own mDNS), no `python3-websockets`
(WebSocket client is stdlib-only, see lib/soloist_ws.py). apt packages: `pipewire wireplumber pipewire-alsa pipewire-pulse curl python3`.

### Paths (every one overridable by env var, for tests)
| Env var | Default | Meaning |
|---|---|---|
| SOLOIST_AUTOUPDATE_HOME | ~/.local/share/soloist-autoupdate | installed copy of repo's bin/ lib/ |
| SOLOIST_CONF | ~/.config/soloist/soloist.conf | config, mode 600 |
| SOLOIST_BIN_DIR | ~/.local/bin | `soloist` binary, `soloist.prev` |
| SOLOIST_DATA_DIR | ~/.local/share/soloist | soloist data + our files: `version.json`, `version.prev.json`, `expired`, `restart-pending`, `.fetch.lock` |
| SOLOIST_CACHE_DIR | ~/.cache/soloist | soloist cache |
| SOLOIST_BASE_URL | https://soloist-builds.spotifycdn.com | non-https only allowed when SOLOIST_TEST_MODE=1 |
| SOLOIST_HEALTH_WAIT | 30 | seconds to wait before post-restart health check |
| SOLOIST_NOWPLAYING_CMD | $SCRIPT_DIR/soloist-nowplaying | used by fetch/update to ask "is it playing?" |
Scripts find siblings via `SCRIPT_DIR=$(dirname "$(readlink -f "$0")")`; lib is `$SCRIPT_DIR/../lib`.
Tests override `systemctl`, `curl` etc. by putting fakes first in PATH. Tests MUST NEVER touch the real
~/.local/share/soloist, ~/.config, or real systemd units: always set every path var to a temp dir.

### Config file `soloist.conf`
`KEY=value` lines, `#` comments, value optionally in single quotes (installer writes single-quoted, escaping `'`
as `'\''`). NEVER `source` it: parse with a small reader (bash: lib/soloist-common.sh `conf_get KEY`; python: same rules).
Keys: DEVICE_NAME (req), API_KEY (req), INITIAL_VOLUME (blank=omit flag), PIPEWIRE_DEVICE (blank=omit),
WS_ADDR (default 127.0.0.1:9878), CACHE_MB (default 500).

### lib/soloist-common.sh (owned by agent 1, sourced by all bash scripts)
Path defaults above, `conf_get`, `log` (to stderr, prefixed with script name), `build_date_from_version "<--version output>"`
→ YYYY-MM-DD or empty, `days_since YYYY-MM-DD`, `arch_name` (arm64|arm32|x86_64, exit 2 otherwise).

### bin/start-soloist (agent 1)
Reads config. Missing DEVICE_NAME/API_KEY or missing binary → message, exit 0 (sit quietly).
Runs `soloist -n NAME -k KEY -D DATA -C CACHE -z CACHE_MB -w WS_ADDR [-i N] [-d DEV]` as child, forwards
SIGTERM/SIGINT, exits with its code. Exit 10 → create `$DATA/expired` (only if not already there).
Never prints the key.

### bin/soloist-fetch (agent 1)
Options: `--force` (install even if same build), `--no-restart`, `--restart-now` (ignore playing),
`--apply-pending` (no download: only do a pending restart if idle). Exit codes: 0 ok/no-op, 2 arch,
3 no network, 4 bad payload, 5 local error, 6 download/HTTP error, 7 new build failed health check → rolled back.
Flow: lock → download to temp → checks (one regular `soloist` file in archive; ELF magic + machine matches this CPU,
skipped only in SOLOIST_TEST_MODE; `--version` runs; build date parsed; not older than installed; not ≥90 days old)
→ same build as installed and not --force → exit 0 → copy current binary to `soloist.prev`, `version.json` to
`version.prev.json` → atomic rename into place → write version.json (HifiBerry format + build_date_source)
→ remove `expired` flag → restart decision:
  - service not active (or failed) → reset-failed + restart now.
  - active, and `$SOLOIST_NOWPLAYING_CMD --status` prints `playing`, and running build (version.prev.json) age < 83 days,
    and not --restart-now → touch `restart-pending`, exit 0.
  - otherwise restart now (remove `restart-pending`).
→ health check after restart: sleep SOLOIST_HEALTH_WAIT; ok if `systemctl --user show soloist -p ActiveState -p NRestarts`
  is active and NRestarts unchanged. If not ok and `soloist.prev` exists and its build < 90 days old → restore prev
  binary + version.json, restart, log loudly, exit 7.

### bin/soloist-update (agent 1)
Run by timer and path unit. Order: no binary → exit 0 (clear stale flag). `expired` flag → `soloist-fetch --restart-now`.
`restart-pending` → `soloist-fetch --apply-pending`. Age ≥ 60 days (30 if build_date_source≠parsed), missing/bad
version.json, future date → `soloist-fetch`. Else "fresh", exit 0.

### systemd/ (agent 1) — installed to ~/.config/systemd/user/
- soloist.service: ExecStart=%h/.local/share/soloist-autoupdate/bin/start-soloist; After/Wants pipewire.service wireplumber.service;
  After network-online.target; Restart=on-failure; RestartSec=5; **RestartPreventExitStatus=10** (an expired build
  must not loop; the path unit fetches a new one); Conflicts=librespot.service; WantedBy=default.target.
- soloist-update.service: oneshot, ExecStart=%h/.local/share/soloist-autoupdate/bin/soloist-update.
- soloist-update.timer: OnBootSec=10min, OnUnitActiveSec=6h, RandomizedDelaySec=30min.
- soloist-update.path: PathExists=%h/.local/share/soloist/expired, TriggerLimitIntervalSec=1h, TriggerLimitBurst=3.
- squeezelite.service (agent 3 owns this one): as now on this Pi, `squeezelite -n "$(hostname -s)" -o pipewire`.

### lib/soloist_ws.py + bin/soloist-nowplaying + bin/soloist-ctl (agent 2)
- soloist_ws.py: stdlib-only WebSocket client (reference implementation that WORKS against soloist 2.0.0.5:
  local reference script, not included). Handles text frames, fragmentation, ping/pong,
  close. Functions: `connect(addr)`, `command(name, **args)`, `events()` iterator, `get_state()`, `flatten(state)`.
- soloist-nowplaying: default → one JSON object `{status, track, artists[], album, artwork_url (largest),
  artwork{small,default,large,xlarge}, duration_ms, position_ms, volume, uri}`; `--follow` → one JSON line per change;
  `--status` → prints only the status word (playing|paused|idle|buffering). `--ws ADDR:PORT` overrides config WS_ADDR.
  Exit 0 ok, 3 cannot connect, 4 no state/not logged in. 5 s timeout. Run python with `-I`.
- soloist-ctl: `status` (service state, version, build age/days left, pending flags, now playing), `update [--force]`
  (runs soloist-fetch), `pair` (stop service, run soloist --pair with config values, start service), `logs`
  (journalctl --user -u soloist -f), `restart`, `version`. Bash, uses lib/soloist-common.sh.

### install.sh / uninstall.sh / README / LICENSE (agent 3)
- `./install.sh [--dry-run] [--yes] [--no-squeezelite]`. Run as normal user; sudo only for: apt, linger, moving
  /etc/asound.conf (backup to /etc/asound.conf.pre-soloist-autoupdate), squeezelite system service stop+disable.
  Idempotent; re-run = upgrade (copies bin/ lib/ systemd/ again, keeps config). --dry-run prints every action, changes nothing.
  --yes uses defaults; API key from env SOLOIST_API_KEY. Hidden key prompt (`read -rs`), conf written with umask 077.
- Steps: checks → apt → linger → audio stack (asound.conf, allowed-rates drop-in config/pipewire/10-allowed-rates.conf,
  restart pipewire only if drop-in changed, set HiFiBerry sink default if found, sink volume 1.0) → warn/offer to stop
  librespot/raspotify/spotifyd → optional squeezelite migration (only if system squeezelite exists; ask, default yes;
  `systemctl stop` AND `disable`, since it is an init script) → config → copy files + symlinks into ~/.local/bin →
  daemon-reload → soloist-fetch --no-restart → enable --now units → final message.
- uninstall.sh `[--purge]`: disable/stop our units, remove installed files and symlinks; --purge also config, binary,
  data, cache. Does not remove apt packages or undo audio stack (prints how).
- README.md: what/why, install, update (`git pull && ./install.sh`), uninstall, soloist-ctl, now-playing,
  audio notes (PipeWire, squeezelite, DAC volume), security notes (API key visible in `ps` to same user/root;
  WebSocket has no auth so stays on 127.0.0.1; soloist uploads crash reports to Spotify), credit + link to
  hifiberry/soloist-wrapper. LICENSE: MIT, our copyright + HifiBerry's notice from their debian/copyright.
- .gitignore.

### Tests
`tests/run.sh` runs everything; plain bash (no bats) + `python3 -I -m unittest`. shellcheck used if installed.
Agent 1: tests/test_fetch.sh, test_update.sh, test_start.sh (fake soloist script, fake archive via file://, fake
systemctl + fake nowplaying in PATH). Agent 2: tests/test_ws.py with a stdlib fake WebSocket server. Agent 3:
tests/test_install.sh (--dry-run with temp HOME; config writing/quoting). Each agent writes its own test file(s);
agent 3 writes tests/run.sh that runs all `tests/test_*.sh` and `tests/test_*.py`.
