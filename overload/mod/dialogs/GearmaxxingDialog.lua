-- Gearmaxxing -- dialog.
-- Six one-click stat buttons with estimated totals, a 3-outfit snapshot stack
-- (Revert / Latest / Older / Oldest), saved named loadouts, and a status line.
-- All game work goes through mod.gearmaxxing.actions; this file only does UI.

require "engine.class"
local Dialog = require "engine.ui.Dialog"
local Button = require "engine.ui.Button"
local Textzone = require "engine.ui.Textzone"
local Textbox = require "engine.ui.Textbox"
local Dropdown = require "engine.ui.Dropdown"
local Config = require "mod.gearmaxxing.config"
local Actions = require "mod.gearmaxxing.actions"
local Metric = require "mod.gearmaxxing.metric"

local SAVED_VISIBLE = 6
local HISTORY_LABELS = { "Latest", "Older", "Oldest" }

-- ---------------------------------------------------------------------------
-- Pure helpers (no game state).  Exposed on _M.helpers for headless tests.
-- ---------------------------------------------------------------------------

local function count_snapshot_items(snapshot)
	local count = 0
	if type(snapshot) ~= "table" then return count end
	for inven_id, slots in pairs(snapshot) do
		if type(inven_id) == "number" and type(slots) == "table" then
			for _ in pairs(slots) do count = count + 1 end
		end
	end
	return count
end

local function build_saved_entries(loadouts)
	local entries = {}
	for _, info in ipairs(loadouts or {}) do
		if type(info) == "table" and type(info.name) == "string" then
			local count = info.count or 0
			entries[#entries + 1] = {
				name = ("%s (%d item%s)"):format(info.name, count, count == 1 and "" or "s"),
				id = info.name,
				count = count,
			}
		end
	end
	return entries
end

local function find_saved_index(entries, name)
	for i, entry in ipairs(entries or {}) do
		if entry.id == name then return i end
	end
	return 1
end

local function saved_signature(entries)
	local parts = {}
	for _, entry in ipairs(entries or {}) do
		parts[#parts + 1] = ("%s:%d"):format(tostring(entry.id), entry.count or 0)
	end
	return table.concat(parts, "|")
end

local function format_value(value)
	if type(value) ~= "number" then return "?" end
	if math.abs(value - math.floor(value + 0.5)) < 1e-6 then
		return tostring(math.floor(value + 0.5))
	end
	return ("%.1f"):format(value)
end

local function estimate_text(info)
	if type(info) ~= "table" then return "-" end
	local current = info.current
	local estimated = info.estimated
	if type(current) == "number" and type(estimated) == "number" then
		return ("%s -> %s"):format(format_value(current), format_value(estimated))
	elseif type(estimated) == "number" then
		return ("-> %s"):format(format_value(estimated))
	elseif type(current) == "number" then
		return ("%s -> ?"):format(format_value(current))
	end
	return "-"
end

local function history_label(index, entry)
	local name = HISTORY_LABELS[index] or ("Slot " .. tostring(index))
	if not entry then return name .. " -" end
	return ("%s (%d)"):format(name, entry.count or 0)
end

local helpers = {
	count_snapshot_items = count_snapshot_items,
	build_saved_entries = build_saved_entries,
	find_saved_index = find_saved_index,
	saved_signature = saved_signature,
	format_value = format_value,
	estimate_text = estimate_text,
	history_label = history_label,
}

-- ---------------------------------------------------------------------------

module(..., package.seeall, class.inherit(Dialog))

_M.helpers = helpers

-- Marker used by hooks/load.lua to keep exactly one dialog open.
_M.GEARMAXXING_DIALOG = true

local function current_player()
	if type(game) ~= "table" then return nil end
	local p = game.player
	if not p or p.dead then return nil end
	return p
end

local function item_word(count)
	return count == 1 and "" or "s"
end

function _M:init(game)
	Dialog.init(self, Config.DIALOG_TITLE, 620, 420)

	self.saved_entries = {}
	self.saved_name = nil
	self.saved_sig = nil
	self.name_input = ""
	self.pending_overwrite = nil
	self.pending_delete = nil
	self.history_entries = {}

	self.c_help = Textzone.new{
		width = self.iw - 20,
		auto_height = true,
		text = "#GOLD##{bold}#Click a stat button to snapshot your current outfit if needed and maximize that stat.#{normal}#\nNumbers show current -> estimated total. Revert restores the latest snapshot; Older/Oldest restore earlier outfits.",
	}

	self.stat_buttons = {}
	local stat_uis = {}
	for i, def in ipairs(Config.STAT_BUTTONS or {}) do
		local column = (i - 1) % 3
		local row = math.floor((i - 1) / 3)
		local x = 10 + column * 200
		local y = 52 + row * 36
		local button = Button.new{
			width = 78,
			text = def.label,
			fct = function() self:doStat(def.id) end,
		}
		local estimate = Textzone.new{
			auto_width = true,
			auto_height = true,
			can_focus = false,
			text = "-",
		}
		self.stat_buttons[#self.stat_buttons + 1] = {
			id = def.id,
			label = def.label,
			button = button,
			estimate = estimate,
		}
		stat_uis[#stat_uis + 1] = { left = x, top = y, ui = button }
		stat_uis[#stat_uis + 1] = { left = x + 88, top = y + 5, ui = estimate }
	end

	self.c_history_label = Textzone.new{
		auto_width = true,
		auto_height = true,
		text = "#GOLD##{bold}#Outfits:#{normal}#",
	}

	self.c_revert = Button.new{
		text = "Revert",
		fct = function() self:doRevert() end,
	}

	self.history_buttons = {}
	local history_uis = {}
	for i = 1, Config.STACK_SIZE or 3 do
		local index = i
		local button = Button.new{
			width = 96,
			text = history_label(i, nil),
			fct = function() self:doRestoreHistory(index) end,
		}
		self.history_buttons[i] = button
		history_uis[#history_uis + 1] = {
			left = 205 + (i - 1) * 120,
			top = 122,
			ui = button,
		}
	end

	self.c_status = Textzone.new{
		width = self.iw - 20,
		height = 52,
		has_box = true,
		text = "Pick a stat to maximize. Clicking a stat again while still in a generated outfit swaps from the same snapshot.",
	}

	self.c_saved_label = Textzone.new{
		auto_width = true,
		auto_height = true,
		text = "#GOLD##{bold}#Saved loadouts:#{normal}#",
	}

	self.c_saved = Dropdown.new{
		width = 300,
		list = {},
		nb_items = SAVED_VISIBLE,
		fct = function(item) self:selectSaved(item) end,
	}

	self.c_name = Textbox.new{
		title = "Name: ",
		text = "",
		chars = 24,
		max_len = 40,
		fct = function(text) self.name_input = text end,
		on_change = function(text) self.name_input = text end,
	}

	self.c_save_loadout = Button.new{
		text = "Save Current",
		fct = function() self:doSaveLoadout() end,
	}
	self.c_apply_loadout = Button.new{
		text = "Apply",
		fct = function() self:doApplyLoadout() end,
	}
	self.c_rename_loadout = Button.new{
		text = "Rename",
		fct = function() self:doRenameLoadout() end,
	}
	self.c_delete_loadout = Button.new{
		text = "Delete",
		fct = function() self:doDeleteLoadout() end,
	}
	self.c_close = Button.new{
		text = "Close",
		fct = function() self:doClose() end,
	}

	local ui_entries = {
		{ left = 10, top = 8, ui = self.c_help },
		{ left = 10, top = 128, ui = self.c_history_label },
		{ left = 96, top = 122, ui = self.c_revert },
	}
	for _, entry in ipairs(stat_uis) do ui_entries[#ui_entries + 1] = entry end
	for _, entry in ipairs(history_uis) do ui_entries[#ui_entries + 1] = entry end
	ui_entries[#ui_entries + 1] = { left = 10, top = 162, ui = self.c_status }
	ui_entries[#ui_entries + 1] = { left = 10, top = 226, ui = self.c_saved_label }
	ui_entries[#ui_entries + 1] = { left = 140, top = 222, ui = self.c_saved }
	ui_entries[#ui_entries + 1] = { left = 10, top = 252, ui = self.c_name }
	ui_entries[#ui_entries + 1] = { left = 10, top = 286, ui = self.c_save_loadout }
	ui_entries[#ui_entries + 1] = { left = 130, top = 286, ui = self.c_apply_loadout }
	ui_entries[#ui_entries + 1] = { left = 215, top = 286, ui = self.c_rename_loadout }
	ui_entries[#ui_entries + 1] = { left = 310, top = 286, ui = self.c_delete_loadout }
	ui_entries[#ui_entries + 1] = { right = 10, bottom = 10, ui = self.c_close }
	self:loadUI(ui_entries)
	self:setupUI()

	self.key:addBinds{
		EXIT = function()
			self:doClose()
		end,
	}

	self:refreshState()
end

function _M:doClose()
	game:unregisterDialog(self)
end

function _M:clearPending()
	self.pending_overwrite = nil
	self.pending_delete = nil
end

--- Rebuild the saved-loadout dropdown from actor state, preserving selection
-- by name when possible.
function _M:syncSavedDropdown()
	local entries = self.saved_entries or {}
	local previous = self.saved_name

	local valid = false
	for _, entry in ipairs(entries) do
		if entry.id == self.saved_name then valid = true break end
	end
	if not valid then
		self.saved_name = entries[1] and entries[1].id or nil
	end

	if self.c_saved and self.c_saved.c_list then
		local cl = self.c_saved.c_list
		local sig = saved_signature(entries)
		if sig ~= self.saved_sig then
			self.c_saved.list = entries
			cl.list = entries
			cl:generate()
			self.saved_sig = sig
		end
		cl.sel = find_saved_index(entries, self.saved_name)
		local max_display = cl.max_display or #entries
		if max_display > 0 then
			if cl.sel < cl.scroll then
				cl.scroll = cl.sel
			elseif cl.sel >= cl.scroll + max_display then
				cl.scroll = math.max(1, cl.sel - max_display + 1)
			end
		end
	end

	if self.saved_name ~= previous and self.saved_name then
		self:setNameInput(self.saved_name)
	end
end

function _M:updateHistoryButtons(history)
	for i, button in ipairs(self.history_buttons or {}) do
		local text = history_label(i, history[i])
		if button.text ~= text then
			button.text = text
			button:generate()
		end
	end
end

function _M:updateStatEstimates(p)
	local ids = {}
	for _, entry in ipairs(self.stat_buttons or {}) do ids[#ids + 1] = entry.id end
	local estimates = p and Actions.stat_estimates(p, ids) or {}
	local state = p and Actions.state(p) or nil
	local active_id = state and state.active_metric
	for _, entry in ipairs(self.stat_buttons or {}) do
		local text = estimate_text(estimates[entry.id])
		if active_id == entry.id then text = "* " .. text end
		if entry.estimate.text ~= text then
			entry.estimate.text = text
			entry.estimate:generate()
		end
	end
end

--- Rebuild stat estimates, snapshot-stack buttons, and saved-loadout widgets.
function _M:refreshState()
	local p = current_player()
	self.history_entries = p and Actions.history(p) or {}
	self:updateHistoryButtons(self.history_entries)
	self:updateStatEstimates(p)
	self.saved_entries = build_saved_entries(p and Actions.loadouts(p) or {})
	self:syncSavedDropdown()
end

function _M:setStatus(text)
	self.c_status.text = tostring(text or "")
	self.c_status:generate()
end

function _M:setNameInput(text)
	self.name_input = tostring(text or "")
	if self.c_name and self.c_name.setText then
		self.c_name:setText(self.name_input)
	end
end

function _M:getNameInput()
	if self.c_name and self.c_name.text then return self.c_name.text end
	return self.name_input or ""
end

function _M:selectSaved(item)
	if not item or not item.id then return end
	if self.saved_name ~= item.id then
		self.saved_name = item.id
		self:clearPending()
		self:setNameInput(item.id)
	end
	self:setStatus(("Selected saved loadout: %s."):format(item.id))
end

function _M:doStat(metric_id)
	local p = current_player()
	if not p then
		self:setStatus("No living character.")
		return
	end

	self:clearPending()
	local ok, info = Actions.select_stat(p, metric_id)
	self:refreshState()
	if ok then
		local metric = Metric.get(metric_id)
		local msg = ("Maximized %s."):format(metric and (metric.label or metric.id) or metric_id)
		local applied = info and info.applied_score
		if type(applied) == "number" then
			msg = msg .. (" Gear bonus %s."):format(format_value(applied))
		else
			msg = msg .. " Gear bonus unavailable."
		end
		if info and info.snapshot_pushed then msg = msg .. " Snapshot saved." end
		self:setStatus(msg)
	else
		self:setStatus(("Maximize failed: %s"):format(tostring(info or "unknown error")))
	end
end

function _M:doRevert()
	local p = current_player()
	if not p then
		self:setStatus("No living character.")
		return
	end
	if not Actions.has_snapshot(p) then
		self:setStatus("Click a stat button first to take a snapshot.")
		return
	end

	self:clearPending()
	local ok, err = Actions.revert(p)
	self:refreshState()
	if ok then
		self:setStatus("Reverted to latest snapshot.")
	else
		self:setStatus(("Revert failed: %s"):format(tostring(err or "unknown error")))
	end
end

function _M:doRestoreHistory(index)
	local p = current_player()
	if not p then
		self:setStatus("No living character.")
		return
	end
	local history = Actions.history(p)
	if not history[index] then
		self:setStatus("No snapshot in that slot.")
		return
	end

	self:clearPending()
	local ok, err = Actions.restore_snapshot(p, index)
	self:refreshState()
	if ok then
		if index == 1 then
			self:setStatus("Reverted to latest snapshot.")
		else
			self:setStatus("Restored older snapshot.")
		end
	else
		self:setStatus(("Restore failed: %s"):format(tostring(err or "unknown error")))
	end
end

function _M:doSaveLoadout()
	local p = current_player()
	if not p then
		self:setStatus("No living character.")
		return
	end

	local clean = Actions.normalize_loadout_name(self:getNameInput())
	if not clean then
		self.pending_overwrite = nil
		self:setStatus("Enter a loadout name (1-40 characters).")
		return
	end

	local exists = false
	for _, entry in ipairs(self.saved_entries or {}) do
		if entry.id == clean then exists = true break end
	end
	if exists and self.pending_overwrite ~= clean then
		self.pending_delete = nil
		self.pending_overwrite = clean
		self:setStatus(("Loadout '%s' already exists. Click Save Current again to overwrite."):format(clean))
		return
	end

	self:clearPending()
	local ok, info = Actions.save_loadout(p, clean)
	if ok then
		self.saved_name = info.name
		self:setNameInput(info.name)
		self:refreshState()
		local action = info.overwritten and "Overwrote" or "Saved"
		self:setStatus(("%s loadout '%s' (%d item%s)."):format(
			action, info.name, info.count, item_word(info.count)))
	else
		self:setStatus(("Save failed: %s"):format(tostring(info or "unknown error")))
	end
end

function _M:doApplyLoadout()
	local p = current_player()
	if not p then
		self:setStatus("No living character.")
		return
	end
	if not self.saved_name then
		self:setStatus("No saved loadout selected.")
		return
	end

	self:clearPending()
	local ok, info = Actions.apply_loadout(p, self.saved_name)
	self:refreshState()
	if ok then
		self:setStatus(("Applied loadout '%s' (%d item%s restored)."):format(
			info.name, info.restored, item_word(info.restored)))
	else
		self:setStatus(("Apply failed: %s"):format(tostring(info or "unknown error")))
	end
end

function _M:doRenameLoadout()
	local p = current_player()
	if not p then
		self:setStatus("No living character.")
		return
	end
	if not self.saved_name then
		self:setStatus("No saved loadout selected.")
		return
	end

	local old_name = self.saved_name
	local clean = Actions.normalize_loadout_name(self:getNameInput())
	if not clean then
		self.pending_delete = nil
		self:setStatus("Enter a new loadout name (1-40 characters).")
		return
	end

	self:clearPending()
	local ok, info = Actions.rename_loadout(p, old_name, clean)
	if ok then
		self.saved_name = info.name
		self:setNameInput(info.name)
		self:refreshState()
		if info.unchanged then
			self:setStatus(("Loadout is already named '%s'."):format(info.name))
		else
			self:setStatus(("Renamed '%s' to '%s'."):format(info.old_name, info.name))
		end
	else
		self:refreshState()
		self:setStatus(("Rename failed: %s"):format(tostring(info or "unknown error")))
	end
end

function _M:doDeleteLoadout()
	local p = current_player()
	if not p then
		self:setStatus("No living character.")
		return
	end
	if not self.saved_name then
		self:setStatus("No saved loadout selected.")
		return
	end

	local target = self.saved_name
	if self.pending_delete ~= target then
		self.pending_overwrite = nil
		self.pending_delete = target
		self:setStatus(("Click Delete again to delete loadout '%s'."):format(target))
		return
	end

	self:clearPending()
	local ok, err = Actions.delete_loadout(p, target)
	if ok then
		local deleted = target
		self.saved_name = nil
		self:refreshState()
		if not self.saved_name then self:setNameInput("") end
		self:setStatus(("Deleted loadout '%s'."):format(deleted))
	else
		self:refreshState()
		self:setStatus(("Delete failed: %s"):format(tostring(err or "unknown error")))
	end
end

return _M
