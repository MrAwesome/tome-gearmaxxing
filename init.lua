long_name = "Gearmaxxing"
short_name = "gearmaxxing"
for_module = "tome"
version = {1,7,6}
addon_version = {1,0,0}
weight = 100
author = {"Glenn Hope", "glenn.alexander.hope@gmail.com"}
description = [[Temporarily maximize one stat with your carried gear, then revert to the exact previous loadout.

Current status: implemented (P0-P7) -- Snapshot, Maximize (one stat), Revert, metric selection, and saved named loadouts work.

Implemented:
* Snapshot the current worn and weapon-set loadout
* Maximize one stat (str, dex, con, mag, wil, cun, or lck)
* Revert to the snapshot exactly
* Choose the stat metric in the dialog
* Save, apply, rename, and delete named loadouts

Adds hotkey:
* Control-Shift-G: open the Gearmaxxing dialog
]]
tags = {"equipment", "utility"}

overload = true
hooks = true
