long_name = "Gearmaxxing"
short_name = "gearmaxxing"
for_module = "tome"
version = {1,7,6}
addon_version = {1,0,0}
weight = 100
author = {"Glenn Hope", "glenn.alexander.hope@gmail.com"}
description = [[Temporarily maximize one stat with your carried gear, then revert to the exact previous loadout.

Current status: implemented (P0-P7 + one-click stat UI) -- stat buttons with estimated totals, 3-outfit snapshot stack, Revert, and saved named loadouts work.

Implemented:
* Six one-click stat buttons (STR, DEX, CON, MAG, WIL, CUN) with estimated totals
* Auto-snapshot current manual outfit; reuse baseline when switching stats
* 3-outfit snapshot stack with Revert / Latest / Older / Oldest restore
* Save, apply, rename, and delete named loadouts

Adds hotkey:
* Control-Shift-G: open the Gearmaxxing dialog
]]
tags = {"equipment", "utility"}

overload = true
hooks = true
