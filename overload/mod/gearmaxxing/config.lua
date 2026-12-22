-- Gearmaxxing -- keybind/UI constants and future options.
-- P1 owner. Keep this file free of game logic; later phases may add option
-- defaults here through the orchestrator.

local Config = {}

-- Key order is sym:<key>:<ctrl>:<shift>:<alt>:<meta>.
Config.KEYBIND_DEFAULT = "sym:_g:true:true:false:false" -- Ctrl+Shift+G
Config.KEYBIND_TYPE = "GEARMAXXING"
Config.KEYBIND_GROUP = "miscellaneous"
Config.KEYBIND_NAME = "Gearmaxxing loadout swap"

Config.DIALOG_TITLE = "Gearmaxxing"

-- Number of automatic/manual outfits remembered in the snapshot stack.
Config.STACK_SIZE = 3

-- Six primary-stat toggle buttons shown in the dialog (LCK intentionally
-- omitted).  Order is row-major in a 3-column grid.
Config.STAT_BUTTONS = {
	{ id = "stat:str", label = "STR" },
	{ id = "stat:dex", label = "DEX" },
	{ id = "stat:con", label = "CON" },
	{ id = "stat:mag", label = "MAG" },
	{ id = "stat:wil", label = "WIL" },
	{ id = "stat:cun", label = "CUN" },
}

return Config
