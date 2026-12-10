# CLAUDE.md -- Subsonic Hi-Fi NAVI-AZ95 (RetroXR mod, id `xargon.subsonic`)

A hi-fi that plays a Subsonic-API server (Navidrome) and online radio (AzuraCast / Icecast).

**Not a Godot project on its own.** It is authored inside a RetroXR checkout through a symlink:
`RetroXR/mods/xargon.subsonic -> /home/xargon/gits/subsonic-hifi` (`RetroXR/mods/` is gitignored there).
**RetroXR itself is never modified by this mod.** Gaps in the mod API go into `docs/upstream-proposal.md`.

Plan: `~/.claude/plans/pasted-content-id-bd2d-subsonic-staged-flurry.md`.

## Renamed from `xenu.subsonic` (2026-12-08)

The id is `xargon.subsonic` now, and it is written into the player's things: object types in saved rooms, the data folder, the room folders. `scripts/legacy_ids.gd` (called first in `register`, once, marked by `.legacy_ids_done`) moves them: the data folder is renamed whole, the `"xenu.subsonic:"` and `res://mods/xenu.subsonic/` strings in `user://scenes/**.json` are rewritten, room folders named by id are renamed. `user://mods.json` is the game's and is left alone: the renamed mod arrives switched off. The old pack, if still installed, is a SECOND mod: it must be removed. `tests/legacy_ids_tests.gd` (pure, a scratch folder). Do not write the old id anywhere else; the `XENU_*` environment variables of the probes are not ids and kept their names.

## Rules

- Commits in English, RetroXR's conventional style (`feat(scope): ...`), NO Co-Authored-By trailer.
- Pack every round: `python3 tools/pack.py` -> `~/retroxr/mods/xargon.subsonic.zip`; name the zip to the user.
- Releases and mod.io: a push to `main` runs `.github/workflows/release.yml`, which computes the version from the
  commits (`feat` minor, `fix`/`perf` patch, breaking the major), creates the GitHub release and adds the same zip to
  mod.io via `tools/publish_modio.py`. Never upload to mod.io by hand, and never change the mod's visibility there.
  Repo: `XargonWan/retroxr-subsonic-hifi`; mod.io slug from the repo variable `MODIO_MOD_SLUG`.
- Pushes to `main` only when the user asks for them. A commit that must not release anything gets `[skip ci]`
  (or `chore`/`docs`/`ci`).
- The test server password is never written to a file in this repo (use env vars / `.env.local`, gitignored).
  Store only salt + token; never log a URL with `t=`, `s=` or `p=` in it.
- The supplied NAVI model zips have no licence: proportion reference only, never packed.
- Godot does not run in the Claude sandbox: tests go through `flatpak-spawn --host` (host `/tmp` is not ours).
- Log with `[Subsonic]` tags on every decision and early return.

## Layout

- `scripts/sb_api.gd`, `radio.gd`, `sb_config.gd`, `sb_cache.gd`, `sb_pages.gd` -- pure logic (tests/pure_tests.gd).
- `scripts/sb_central.gd` -- **the game's own connection** (2026-12-09): a RetroXR whose ModApi has `media_servers()` signs in to
  Subsonic / Navidrome once, in OPTIONS > Connectors, and answers for every object. `mod_main.gd` calls `Central.adopt(api)`; with it
  `SbClient` makes every call through the game (`_central_call` / `_central_download` / `_central_bytes`, `url_for` = `open_url`),
  its `base` and `user` are the game's, no salt or token is held, `set_server` / `sign_in` / `sign_out` do nothing and the TAB menu's
  Server tab shows a note instead of the fields. A RetroXR without `media_servers()` keeps the own sign-in exactly as before (the
  old-build fallback: do not remove it). `tests/central_tests.tscn`. The suites run `--no-mods`, so `Central.ms` is null in them
  unless a test sets it.
- `scripts/sb_client.gd` -- REST + downloads. `scripts/hifi_browser.gd` -- what a press on the screen / the unit's keys does.
- `scripts/subsonic_hifi.gd` -- the object (a `RetroAudioPlayer` with a queue instead of a disc), `hifi_model.gd` its body,
  `hifi_screen.gd` the LCD, `hifi_options_panel.gd` + `hifi_options_2d.gd` the TAB menu.
- Tests: `python3 tests/run_all.py [filter]` (pure, browser, register, hifi); `tests/run_live.py` against the real servers
  (login from `.env.local` / environment; `SB_LIVE_PLAY=1` also plays through the deck); `body_render_probe` and
  `menu_render_probe` are windowed (images to `$OUT`).
- `docs/upstream-proposal.md` -- what the mod API lacked; nothing is sent upstream without the user's go-ahead.

## Rules that bit

- A script constant named `Panel` (or any native class) fails the whole script to parse. `Node` already has `_get`.
- `_enter_tree` runs before the base deck's `@onready` lookups: remove base-scene nodes there, not in `_setup_loader`.
- A first-time server transcode of a long track can take longer than a test's patience: raw is the default quality.
- Never `pkill -f` / `pgrep -f` a pattern that is in your own command line.
