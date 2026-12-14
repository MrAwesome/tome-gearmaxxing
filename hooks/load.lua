-- Gearmaxxing -- hook registration.
-- Registers the keybind and opens a single dialog instance on demand.
-- No loadout/swap logic lives here.

local KeyBind = require "engine.KeyBind"
local Config = require "mod.gearmaxxing.config"

class:bindHook("ToME:load", function(self, data)
	KeyBind:defineAction{
		-- Key order is sym:<key>:<ctrl>:<shift>:<alt>:<meta>.
		-- Ctrl+Shift+G.
		default = { Config.KEYBIND_DEFAULT },
		type = Config.KEYBIND_TYPE,
		group = Config.KEYBIND_GROUP,
		name = Config.KEYBIND_NAME,
	}
end)

class:bindHook("ToME:runDone", function(self, data)
	local function gearmaxxing_dialog_open()
		for _, dialog in ipairs(game.dialogs or {}) do
			if dialog and dialog.GEARMAXXING_DIALOG then return true end
		end
		return false
	end

	game.key:addBinds{
		[Config.KEYBIND_TYPE] = function()
			local p = game.player
			if not p or p.dead then return end
			if gearmaxxing_dialog_open() then return end
			local GearmaxxingDialog = require("mod.dialogs.GearmaxxingDialog")
			game:registerDialog(GearmaxxingDialog.new(game))
		end,
	}
end)
