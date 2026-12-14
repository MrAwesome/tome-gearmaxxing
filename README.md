# Gearmaxxing

A ToME 1.7.6 addon for temporarily maximizing one stat with carried gear, then
reverting to the exact previous loadout.

Current status: **implemented (P0–P7)**. Snapshot, Maximize (one stat), Revert,
the metric dialog, and saved named loadouts work. Basic in-game verification
passed for Snapshot → Maximize → Revert, including gear with equip requirements.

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
| `overload/mod/dialogs/GearmaxxingDialog.lua` | Metric selector and action dialog |

## Keybind

`Ctrl+Shift+G` (`sym:_g:true:true:false:false`) opens the Gearmaxxing dialog.
The dialog provides Snapshot, Maximize, Revert, Close, and saved named loadouts:
type a name and Save Current, pick one from the dropdown, then Apply, Rename, or
Delete. Only one dialog instance is kept open at a time.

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
