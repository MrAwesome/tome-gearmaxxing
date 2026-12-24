# Gearmaxxing

A ToME 1.7.6 addon for temporarily maximizing one stat with carried gear, then
reverting to the exact previous loadout.

Current status: **implemented (P0–P7 + one-click stat UI)**. Stat buttons with
estimated totals, a 3-outfit snapshot stack, Revert, and saved named loadouts
work. Basic in-game verification passed for Snapshot → Maximize → Revert,
including gear with equip requirements.

## Files

| Path | Role |
|------|------|
| `init.lua` | Addon metadata |
| `hooks/load.lua` | Keybind registration and single-dialog entry point |
| `overload/mod/gearmaxxing/config.lua` | Keybind/UI constants |
| `overload/mod/gearmaxxing/loadout.lua` | Worn + QS loadout model, target selection |
| `overload/mod/gearmaxxing/metric.lua` | Metric abstraction |
| `overload/mod/gearmaxxing/special.lua` | 1.7.6 conditional stat map |
| `overload/mod/gearmaxxing/swap.lua` | Swap engine, validation, rollback, energy |
| `overload/mod/gearmaxxing/actions.lua` | Snapshot/Maximize/Revert orchestration |
| `overload/mod/dialogs/GearmaxxingDialog.lua` | Stat buttons, snapshot stack, and saved-loadout dialog |

## Keybind

`Ctrl+Shift+G` (`sym:_g:true:true:false:false`) opens the Gearmaxxing dialog.

- Six stat buttons: `STR`, `DEX`, `CON`, `MAG`, `WIL`, `CUN` (no LCK), each with
  `current -> estimated total` next to it.
- Clicking a stat snapshots the current manual outfit if it is not already a
  generated result, then maximizes that stat. Switching stats while still in a
  generated outfit reuses the same baseline snapshot.
- Snapshot stack holds up to 3 manual outfits: `Revert`/`Latest` restore the
  latest, `Older`/`Oldest` restore older ones (restored entry moves to latest).
- Saved loadouts: name box + `Save Current`, dropdown, `Apply`, `Rename`,
  `Delete` (second click confirms overwrite/delete).
- Only one dialog instance is kept open at a time.

## Local testing

T-Engine only scans addon directories named `tome-*` (or `.teaa` archives).
Install or symlink this directory as `tome-gearmaxxing` in the target machine's
ToME `game/addons/` folder:

```sh
ln -sfn ~/code/addon-testing/tome-gearmaxxing \
  ~/t-engine4-linux64-1.7.6/game/addons/tome-gearmaxxing
```

Then start ToME 1.7.6 and press `Ctrl+Shift+G` after loading a character.

Headless core regression test (Lua 5.1, no game binary needed):

```sh
lua5.1 tests/test_core.lua
```

Headless dialog layout/click regression test (mocked engine UI):

```sh
lua5.1 tests/test_dialog_ui.lua
```
