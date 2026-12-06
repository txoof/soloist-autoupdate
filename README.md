# soloist-autoupdate

Installs Spotify Soloist (Spotify Connect) on a Raspberry Pi and keeps it updated in the background.

Soloist makes your Pi show up as a speaker in the Spotify app. All sound goes through
PipeWire. The installer is made for a Pi with a HiFiBerry sound card, but it also works with
other outputs. It keeps squeezelite working next to soloist.

This project is not affiliated with Spotify or HiFiBerry. It does not contain Soloist.
Each Pi downloads its own copy from Spotify.

## What you need
- A Raspberry Pi running Raspberry Pi OS or Debian (64-bit or 32-bit), with systemd.
- A soloist API key from Spotify.
- A user account with sudo rights. Do not run the installer as root.

## Install

### Before you start: get an API key
Soloist needs an API key from Spotify, and you need a Spotify Premium account to create one.
1. Read Spotify's guide: https://developer.spotify.com/documentation/soloist/tutorials/getting-started
2. Log in with your Premium account (this creates your developer account if you have none): https://developer.spotify.com/dashboard
3. Open https://developer.spotify.com/dashboard/soloist, accept the terms if asked, and click "Generate".

Keep the key private, like a password. The installer shows these steps again when it asks for the key.

### Run the installer
Option 1: run it straight from GitHub.
```
curl -fsSL https://raw.githubusercontent.com/txoof/soloist-autoupdate/main/install.sh | bash
```
This downloads the project into a temporary folder, runs the installer from there, and then
deletes the folder. To pass options, add them after `bash -s --`:
```
curl -fsSL https://raw.githubusercontent.com/txoof/soloist-autoupdate/main/install.sh | bash -s -- --dry-run
```
To use another branch or tag, set `SOLOIST_AUTOUPDATE_REF` (for example `curl ... | SOLOIST_AUTOUPDATE_REF=v1.0 bash`).

Option 2: clone the repository first.
```
git clone https://github.com/txoof/soloist-autoupdate && cd soloist-autoupdate && ./install.sh
```
The installer asks two questions: the name to show in Spotify, and your API key
(typing is hidden; an empty or clearly wrong key is asked for again, up to 3 tries). Then open Spotify on your phone and pick that name.

To see what it would do without changing anything, add `--dry-run` (as `./install.sh --dry-run`, or as shown above).
Other options:
- `--yes`: ask nothing. Put the key in the environment first: `SOLOIST_API_KEY=... ./install.sh --yes`. Without the key it prints the steps above and stops.
- `--no-squeezelite`: do not offer to move squeezelite.

The default name is "<hostname> Spotify". If squeezelite also runs on this Pi, it uses the
plain hostname. The different default name avoids confusion in your player lists.

The installer uses sudo only to install packages (`pipewire wireplumber pipewire-alsa
pipewire-pulse curl python3`), to turn on linger (see below), to move `/etc/asound.conf`
aside, and to stop the old system squeezelite service. It prints each sudo command first.
You can run it again at any time. It skips what is already done and keeps your settings.

Before installing, stop any soloist you started by hand. It would use the same data folder and
the same WebSocket port (9878) as the service.

## Update
Soloist builds expire after about 90 days. The updater runs in the background and fetches
a new build before that. It checks that the download is sound, keeps the old build, and goes
back to it if the new one does not start (and does not try that build again). If something
is playing, the restart is postponed and tried again every 6 hours when nothing is playing.
It is forced (the song is cut off) only within 7 days of the build's expiry.

To update this project itself, run the same command again:
```
curl -fsSL https://raw.githubusercontent.com/txoof/soloist-autoupdate/main/install.sh | bash
```
If you cloned it, run `git pull && ./install.sh` instead.
Running the installer again restarts soloist (a short break in playback), so that the new
scripts and the newest build take effect.

## Coming from soloist-pi
This project used to be called soloist-pi. Run the installer once. It finds the old folder
`~/.local/share/soloist-pi`, points the links and services at the new folder, restarts soloist
if it runs, and deletes the old folder. Your config, the soloist program and its data are not
touched. The old setting name `SOLOIST_PI_HOME` still works but is deprecated: use
`SOLOIST_AUTOUPDATE_HOME`. An old backup `/etc/asound.conf.pre-soloist-pi` is still recognised.

## Uninstall
```
./uninstall.sh            # removes services and scripts, keeps your config
./uninstall.sh --purge    # also removes config, the soloist program, data and cache
```
It does not remove packages or undo the audio changes. It prints how to do that.

## Commands
- `soloist-ctl status`: service state, build age, pending restart, what is playing.
- `soloist-ctl update [--force]`: fetch a new build now.
- `soloist-ctl pair`, `logs`, `restart`, `version`.
- `soloist-nowplaying`: print what is playing as JSON. Add `--follow` for one line per change,
  or `--status` for just the state word.

If these are not found, add `~/.local/bin` to your PATH. The installer tells you if needed.

## Where things go
- Scripts: `~/.local/share/soloist-autoupdate` (links in `~/.local/bin`)
- Services: `~/.config/systemd/user/`
- Config: `~/.config/soloist/soloist.conf` (mode 600)
- Soloist program: `~/.local/bin/soloist` (the previous one is `soloist.prev`)
- Data: `~/.local/share/soloist`. Cache: `~/.cache/soloist`.

Soloist runs as a systemd user service, because PipeWire belongs to your user. The installer
turns on "linger" (`loginctl enable-linger`) so your services start at boot without a login.

## Audio notes
- PipeWire plays everything. The installer installs it, and moves `/etc/asound.conf` to
  `/etc/asound.conf.pre-soloist-autoupdate` so that ALSA programs use PipeWire. To undo:
  `sudo mv /etc/asound.conf.pre-soloist-autoupdate /etc/asound.conf` (older versions
  used `.pre-soloist-pi`). If a system squeezelite service
  exists and is not moved to a user service, the file is left in place (squeezelite still uses
  it) and the installer says so.
- A small setting in `~/.config/pipewire/pipewire.conf.d/10-allowed-rates.conf` lets the sound
  card run at the music's own sample rate (44.1 kHz and up) instead of converting everything.
- If a PipeWire output mentions "hifiberry", the installer makes it the default and sets its
  volume to 100%. Otherwise it leaves the default output as it is and tells you which one it is.
- The sound card's own volume (the ALSA mixer "Digital") is left alone. Treat it as the
  overall volume. Change it with `alsamixer` (press F6 to pick the card). The Spotify slider
  changes soloist's software volume only.
- squeezelite: if a system squeezelite service exists, the installer offers to run it as a user
  service instead, with the same player name and output `pipewire`. squeezelite and soloist can
  play at the same time. Their sound is mixed.
- If librespot, raspotify or spotifyd is running, the installer warns you and offers to stop it.
  Run only one Spotify Connect player.
- No Bluetooth packages are installed.

## Security notes
- Soloist only accepts the API key as a command line option. Other users on the Pi, and root, can
  see it with `ps`. Use a Pi that only you and people you trust can log in to.
- The config file holds the key. It has mode 600 (only you can read it). The installer never
  prints the key and never puts it on a command line.
- Soloist has a WebSocket on `127.0.0.1:9878` for now-playing data. It has no password, so it
  listens on this Pi only. Do not change `WS_ADDR` to a public address.
- Soloist starts a helper that uploads crash reports to Spotify (soloist-crashdump.spotify.com).
- Downloads use HTTPS only.

## Tests
```
bash tests/run.sh
```
The tests do not use the network, real services or your home folder. If `shellcheck` is
installed, it also checks all shell scripts.

## Credit
The update design is adapted from [hifiberry/soloist-wrapper](https://github.com/hifiberry/soloist-wrapper)
by HiFiBerry (MIT licence). Their copyright notice is in `LICENSE`.

## Licence
MIT. See `LICENSE`.
