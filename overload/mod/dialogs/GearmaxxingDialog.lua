-- Gearmaxxing -- dialog.
-- Metric selector, Snapshot/Maximize/Revert, saved named loadouts, and a
-- status zone.  All game work goes through mod.gearmaxxing.actions; this file
-- only does UI.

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

local function build_metric_entries(metrics)
	local entries = {}
	for _, metric in ipairs(metrics or {}) do
		if type(metric) == "table" and type(metric.id) == "string" then
			entries[#entries + 1] = {
				name = metric.label or metric.id,
				id = metric.id,
				metric = metric,
			}
		end
	end
	return entries
end

local function find_metric_index(entries, id)
	for i, entry in ipairs(entries or {}) do
		if entry.id == id then return i end
	end
	return 1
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

local function snapshot_summary(has_snapshot, count)
	if not has_snapshot then return "not taken" end
	count = count or 0
	if count == 0 then return "saved (empty)" end
	return ("saved (%d item%s)"):format(count, count == 1 and "" or "s")
end

local function info_text(metric_label, has_snapshot, count)
	return ("#GOLD##{bold}#Metric:#{normal}# %s\n#GOLD##{bold}#Snapshot:#{normal}# %s"):format(
		metric_label or "unknown",
		snapshot_summary(has_snapshot, count))
end

local helpers = {
	count_snapshot_items = count_snapshot_items,
	build_metric_entries = build_metric_entries,
	find_metric_index = find_metric_index,
	build_saved_entries = build_saved_entries,
	find_saved_index = find_saved_index,
	saved_signature = saved_signature,
	snapshot_summary = snapshot_summary,
	info_text = info_text,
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
	Dialog.init(self, Config.DIALOG_TITLE, 560, 440)

	self.metric_entries = build_metric_entries(Metric.list())
	self.metric_id = self.metric_entries[1] and self.metric_entries[1].id or nil

	self.saved_entries = {}
	self.saved_name = nil
	self.saved_sig = nil
	self.name_input = ""
	self.pending_overwrite = nil
	self.pending_delete = nil

	self.c_info = Textzone.new{
		width = self.iw - 20,
		auto_height = true,
		text = info_text(self.metric_entries[1] and self.metric_entries[1].name, false, 0),
	}

	self.c_metric_label = Textzone.new{
		auto_width = true,
		auto_height = true,
		text = "#GOLD##{bold}#Metric:#{normal}#",
	}

	self.c_metric = Dropdown.new{
		width = 240,
		list = self.metric_entries,
		nb_items = math.max(1, #self.metric_entries),
		fct = function(item) self:selectMetric(item) end,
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

	self.c_status = Textzone.new{
		width = self.iw - 20,
		height = self.ih - 190 - 45,
		has_box = true,
		text = "Choose a metric, then Snapshot. Maximize and Revert need a snapshot. Saved loadouts can be applied any time.",
	}

	self.c_snapshot = Button.new{
		text = "Snapshot",
		fct = function() self:doSnapshot() end,
	}
	self.c_maximize = Button.new{
		text = "Maximize",
		fct = function() self:doMaximize() end,
	}
	self.c_revert = Button.new{
		text = "Revert",
		fct = function() self:doRevert() end,
	}
	self.c_close = Button.new{
		text = "Close",
		fct = function() self:doClose() end,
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

	self:loadUI{
		{left = 10, top = 8, ui = self.c_info},
		{left = 10, top = 52, ui = self.c_metric_label},
		{left = 95, top = 48, ui = self.c_metric},
		{left = 10, top = 90, ui = self.c_saved_label},
		{left = 140, top = 86, ui = self.c_saved},
		{left = 10, top = 122, ui = self.c_name},
		{left = 10, top = 158, ui = self.c_save_loadout},
		{left = 130, top = 158, ui = self.c_apply_loadout},
		{left = 215, top = 158, ui = self.c_rename_loadout},
		{left = 310, top = 158, ui = self.c_delete_loadout},
		{left = 10, top = 190, ui = self.c_status},
		{left = 10, bottom = 10, ui = self.c_snapshot},
		{left = 120, bottom = 10, ui = self.c_maximize},
		{left = 230, bottom = 10, ui = self.c_revert},
		{right = 10, bottom = 10, ui = self.c_close},
	}
	self:setupUI()

	-- Dropdown builds its inner List in :positioned(), so select after setupUI.
	self:syncMetricDropdown()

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

--- Keep the dropdown index aligned with the persisted metric.
function _M:syncMetricDropdown()
	if not self.c_metric or not self.c_metric.c_list then return end
	if self.metric_id then
		self.c_metric.c_list.sel = find_metric_index(self.metric_entries, self.metric_id)
	end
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

--- Rebuild the persistent metric/snapshot/saved-loadout summary from actor state.
function _M:refreshState()
	local p = current_player()
	local state = p and Actions.state(p) or nil
	local metric_id = state and state.metric or self.metric_id
	local metric = metric_id and Metric.get(metric_id) or nil
	local label

	if metric then
		self.metric_id = metric.id
		label = metric.label or metric.id
	elseif self.metric_entries[1] then
		-- Unknown/stale persisted id: fall back to the first registered metric.
		self.metric_id = self.metric_entries[1].id
		label = self.metric_entries[1].name
	end

	local has_snapshot = p and Actions.has_snapshot(p) or false
	local count = has_snapshot and count_snapshot_items(state.snapshot) or 0
	self.c_info.text = info_text(label or "not selected", has_snapshot, count)
	self.c_info:generate()

	self.saved_entries = build_saved_entries(p and Actions.loadouts(p) or {})
	self:syncSavedDropdown()
	self:syncMetricDropdown()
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

function _M:selectMetric(item)
	if not item or not item.id then return end

	local p = current_player()
	if not p then
		self:setStatus("No living character.")
		self:syncMetricDropdown()
		return
	end

	local previous = self.metric_id
	if Actions.set_metric(p, item.id) then
		self.metric_id = item.id
		self:refreshState()
		self:setStatus(("Metric selected: %s."):format(item.name or item.id))
	else
		self.metric_id = previous
		self:syncMetricDropdown()
		self:refreshState()
		self:setStatus("Could not select that metric.")
	end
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

function _M:doSnapshot()
	local p = current_player()
	if not p then
		self:setStatus("No living character.")
		return
	end

	self:clearPending()
	local snapshot, err = Actions.snapshot(p)
	self:refreshState()
	if snapshot then
		local count = count_snapshot_items(snapshot)
		self:setStatus(("Snapshot saved (%d item%s)."):format(
			count, item_word(count)))
	else
		self:setStatus(("Snapshot failed: %s"):format(tostring(err or "unknown error")))
	end
end

function _M:doMaximize()
	local p = current_player()
	if not p then
		self:setStatus("No living character.")
		return
	end
	if not Actions.has_snapshot(p) then
		self:setStatus("Snapshot first.")
		return
	end

	self:clearPending()
	local ok, info = Actions.maximize(p, self.metric_id)
	self:refreshState()
	if ok then
		local metric = self.metric_id and Metric.get(self.metric_id)
		local msg = ("Maximized %s."):format(metric and (metric.label or metric.id) or "metric")
		local applied = info and info.applied_score
		if type(applied) == "number" then
			msg = msg .. (" Gear bonus %s."):format(tostring(applied))
		else
			msg = msg .. " Gear bonus unavailable."
		end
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
		self:setStatus("Snapshot first.")
		return
	end

	self:clearPending()
	local ok, err = Actions.revert(p)
	self:refreshState()
	if ok then
		self:setStatus("Reverted to snapshot.")
	else
		self:setStatus(("Revert failed: %s"):format(tostring(err or "unknown error")))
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
