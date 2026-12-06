# Soloist research notes (2026-12-06)

Collected by three Haiku research agents. Web research only, nothing tested on the Pi yet.

## What soloist is
- Official Spotify Connect player from Spotify: https://github.com/spotify/soloist (README only).
  Announced 2026-08-13: https://developer.spotify.com/blog/2026-08-13-introducing-spotify-soloist
- Download (arm64, fits this Pi): https://soloist-builds.spotifycdn.com/soloist_release_arm64.tar.gz
  (also `_arm32` and `_x86_64`). The URL never changes; there is no version list or "latest" check.
- Docs: https://developer.spotify.com/documentation/soloist/tutorials/getting-started
  and https://developer.spotify.com/documentation/soloist/reference/downloads-and-updates
- Needs a Spotify Premium account to create an API key on the developer dashboard. Keep the key secret.
- Terms: do not redistribute the binary. Each machine must download it from Spotify itself.
- Builds expire 90 days after their build date. An expired build exits with code 10.
- `soloist --version` prints the version and build date. No checksums or signatures are published.

## Local API (for now-playing info and control)
- WebSocket API, enabled with `--ws 127.0.0.1:9878` (any port). No password or encryption: keep it on 127.0.0.1.
- Reference: https://developer.spotify.com/documentation/soloist/reference/websocket-api
- Events: auth_state, playback_state (full snapshot), track_changed, playback_changed, volume_changed,
  device_changed, context_changed, options_changed, position_sync, queue_changed, command_result, error.
- Fields (nested):
  - track name: `item.decorations.identity.name`
  - artists: `item.decorations.creators[].entity.decorations.identity.name`
  - album: `item.decorations.parent.entity.decorations.identity.name`
  - artwork: `item.decorations.visual_identity.cover[].url`
  - duration: `item.decorations.playback.duration_ms`; position: `position.position_ms` at `position.timestamp_ms`
  - state: `status` (idle / playing / paused / buffering); `volume` 0-100
- Commands: `{"type":"command","command":"<name>",...}` with play, pause, skip_next, skip_prev, seek,
  set_volume, set_shuffle, set_repeat_context, set_repeat_track, add_to_queue, get_state, get_queue, get_auth_state.
- No MPRIS, D-Bus or event-hook script found in the official player.

## Existing updater projects
| Project | Licence | Activity | Notes |
|---|---|---|---|
| hifiberry/soloist-wrapper | MIT (debian/copyright) | last commit 2026-11-29, company-backed | Best-designed updater; tied to HifiBerry OS for API key and sound card. No rollback. |
| MopigamesYT/soloistd | MPL-2.0 | last push 2026-09-12, 1 maintainer, 6 stars | Supervisor + updater daemon, .deb packages. No rollback documented. |
| TobiasVeiga00/soloist-mpris | MIT | 2026-10-20, 1 maintainer | Weekly timer updater + MPRIS bridge. No rollback. |
| foonerd/alsa_soloist_connect | MIT | 2026-11-24 | Volumio plugin; keeps `.bak` of the old binary; uses the WebSocket for metadata. |
| emieljanson/mello | MIT | 2026-12-02 | Nightly refresh, renews at 45 days. arm64 only. |
| denieuwevorst/LMS_Soloist | MIT | 2026-11-28 | Good archive checks (single tar entry, ELF magic bytes). |
| NixOS/nixpkgs soloist | MIT (packaging) | active | Pins archive hashes via Wayback snapshots. |

## Good practices to copy
- HTTPS only (`curl --fail --proto '=https' --tlsv1.2`), with retries.
- Lock file (flock) so two updates never run at once.
- Download to a staging folder; check: tar has one `soloist` file, it is an ARM64 ELF program,
  `--version` runs, build is newer than the current one and under 90 days old. Only then swap.
- Swap with a rename in the same folder; keep the previous binary as `.bak`.
- After restart, check the service stays up; if not, restore `.bak` (no existing project does this fully).
- Refresh well before expiry (HifiBerry 60 days, mello 45 days). Daily timer with random delay (`RandomizedDelaySec`, `Persistent=true`).
- Treat exit code 10 (expired) as a trigger to update at once.
- Keep the API key in a root-only file, not in the systemd unit.
