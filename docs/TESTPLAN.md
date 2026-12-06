# Test plan: move audio to PipeWire (before writing scripts)

Goal: prove on this Pi that PipeWire can drive the HiFiBerry DAC+, that squeezelite and soloist
both play through it (even at the same time), and that Bluetooth audio works.
Every step can be undone; see "Undo" at the end.

Lines starting with `!` are typed by you in Claude Code (they need your sudo password).
Other steps Claude runs and reports.

## Step 0 — Back up current audio settings
```
! sudo cp -a /etc/asound.conf /etc/asound.conf.pre-pipewire
! sudo cp -a /etc/default/squeezelite /etc/default/squeezelite.pre-pipewire
```

## Step 1 — Install PipeWire and start it at boot for user pi
```
! sudo apt-get install -y pipewire wireplumber pipewire-alsa pipewire-pulse libspa-0.2-bluetooth pulseaudio-utils
! sudo loginctl enable-linger pi
```
- `pipewire-alsa`: lets ALSA programs (like squeezelite) send sound into PipeWire via the ALSA device "pipewire".
- `pipewire-pulse`: lets PulseAudio programs use PipeWire (soloist can use either).
- `libspa-0.2-bluetooth`: Bluetooth audio for PipeWire.
- `pulseaudio-utils`: only the `pactl` test tool; does not install PulseAudio itself.
- linger: user pi's services (PipeWire, soloist) start at boot without anyone logging in.

Then move the old ALSA default aside, because it sends "default" to dmix instead of PipeWire:
```
! sudo mv /etc/asound.conf /etc/asound.conf.disabled
```

## Step 2 — Check PipeWire sees the HiFiBerry (Claude)
- `systemctl --user status pipewire wireplumber`
- `wpctl status` → HiFiBerry DAC+ listed as a sink and set as default (`wpctl set-default <id>` if not)
- Test tone: `pw-play /usr/share/sounds/alsa/Front_Center.wav` → you confirm you hear it.
- Check 44.1 kHz plays without resampling (small config drop-in if needed).

## Step 3 — Squeezelite through PipeWire
Squeezelite now runs as a system service; PipeWire belongs to user pi, so squeezelite moves to a
user service under pi.
```
! sudo systemctl disable --now squeezelite
```
Claude writes `~/.config/systemd/user/squeezelite.service` running
`/usr/bin/squeezelite -n develpi-4 -o pipewire`, enables and starts it.
You play something from Logitech Media Server → confirm sound.

## Step 4 — Soloist by hand (no scripts yet)
You run these yourself (the API key stays in your terminal, never in a file Claude writes):
```
mkdir -p ~/soloist-test && cd ~/soloist-test
curl -fsSL --proto '=https' -o soloist.tgz https://soloist-builds.spotifycdn.com/soloist_release_arm64.tar.gz
tar -xzf soloist.tgz && ./soloist --version
read -rs SOLOIST_API_KEY && export SOLOIST_API_KEY      # paste key, press Enter (hidden)
./soloist -n develpi-4 -k "$SOLOIST_API_KEY" -w 127.0.0.1:9878 -i 50
```
Pick "develpi-4" in the Spotify app, play a song. Claude then reads now-playing info from the
WebSocket on 127.0.0.1:9878.

## Step 5 — Both at once
Play Spotify and squeezelite together → they mix. Stop one → the other keeps playing.

## Step 6 — Bluetooth (direction to be decided)
- A: Pi plays to a Bluetooth speaker/headphones (PipeWire output).
- B: Phone streams to the Pi over Bluetooth, out of the HiFiBerry (Pi acts as a Bluetooth speaker).
  B needs a pairing helper on a headless Pi.

## Undo (back to today's setup)
```
! sudo mv /etc/asound.conf.disabled /etc/asound.conf
! sudo cp -a /etc/default/squeezelite.pre-pipewire /etc/default/squeezelite
systemctl --user disable --now squeezelite pipewire pipewire-pulse wireplumber
! sudo systemctl enable --now squeezelite
! sudo apt-get remove -y pipewire-alsa pipewire-pulse     # optional
! sudo loginctl disable-linger pi                         # optional
```

## Results (2026-12-06)
- Step 0-1: done. Note: a leading `!` inside a chained shell line negates the result and skips later `&&` parts; run sudo lines one per `!`.
- Step 2: PipeWire 1.4.2 drives HiFiBerry DAC+ (`hw:0`, node `alsa_output.platform-soc_sound.stereo-fallback`), default sink.
  Left/right correct. DAC "Digital" mixer set to 80% (-20.5 dB); PipeWire sink volume 1.0.
  alsa test WAVs are mono: use `pw-play --channels 1 --channel-map FL|FR` to test one side.
- Step 3: squeezelite runs as user service `~/.config/systemd/user/squeezelite.service` (`-o pipewire`), enabled.
  Old system service: init-script based, `disable --now` did NOT stop it; needed a separate `systemctl stop`.
  Added `~/.config/pipewire/pipewire.conf.d/10-allowed-rates.conf` → DAC now runs at 44.1 kHz natively (no resampling).
- Step 4: soloist 2.0.0.5 plays via PipeWire, tested with two Spotify accounts. WebSocket `get_state` works:
  track / artists / album / artwork (small, default, large, xlarge) / status / position / duration / volume.
  Reader: a small local test script (stdlib only, not included). Notes: API key visible in `ps`; soloist runs a crashpad
  helper uploading crash reports to soloist-crashdump.spotify.com.
- Step 5: squeezelite + soloist play at the same time (PipeWire mixes them). Acceptable to user, not ideal.
  Possible later feature: when one player starts, pause the other (soloist WS `pause`; squeezelite via LMS JSON-RPC).
- Step 6: Bluetooth DROPPED by user decision (too many layers; neighbours in range). Bluetooth stays off.

## Real install test (2026-12-06)
- `./install.sh` run by user over SSH: finished, soloist plays. soloist.service, soloist-update.timer,
  soloist-update.path, squeezelite all active. Build 2.0.0.5 (20261204). `soloist-ctl status` and
  `soloist-nowplaying` work. Config mode 600.
- Still to test for real: forced update (`soloist-ctl update --force`), rollback with a broken build,
  reboot (services start without login).
- Migration via `curl ... | bash` (2026-12-06): old ~/.local/share/soloist-pi removed, units and links point to
  ~/.local/share/soloist-autoupdate, all services active, settings kept.
- Rollback test (2026-12-06): fake broken build (reports 9.9.9.9, exits 1) served via file:// with SOLOIST_TEST_MODE=1,
  `soloist-fetch --force --restart-now`. Result: installed, restart, health check saw restarts 0 -> 5, rolled back to
  2.0.0.5 (20261204), exit 7, rejected-build written. Service active afterwards. ~35 s total. Test files removed.
- Reboot test (2026-12-06): `sudo reboot`, no login. Spotify and squeezelite both appeared and played (user check).
  After boot: linger on; pipewire, wireplumber, soloist, soloist-update.timer/.path, squeezelite active;
  soloist NRestarts=0; DAC at 44.1 kHz; Digital mixer kept at 80%.
- All planned real tests done. Remaining: calendar checks 2027-02-03 (automatic 60-day update) and
  2027-03-04 (current build 20261204 expires).
