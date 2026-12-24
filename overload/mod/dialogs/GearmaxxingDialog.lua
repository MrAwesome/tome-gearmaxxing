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

-- Lay out widgets left-to-right, wrapping to a new row when needed.  The
-- engine's fixed pixel offsets do not adapt to font size or wrapped text.
local function append_flow(ui_entries, widgets, left, top, max_width, hgap, vgap)
	hgap = hgap or 8
	vgap = vgap or 8
	local rows = {}
	local row
	for _, widget in ipairs(widgets) do
		local w, h = widget.w, widget.h
		if not row or (#row.widgets > 0 and row.w + hgap + w > max_width) then
			row = { widgets = {}, w = 0, h = 0 }
			rows[#rows + 1] = row
		end
		if #row.widgets > 0 then row.w = row.w + hgap end
		row.widgets[#row.widgets + 1] = widget
		row.w = row.w + w
		if h > row.h then row.h = h end
	end
	local y = top
	for _, r in ipairs(rows) do
		local x = left
		for _, widget in ipairs(r.widgets) do
			ui_entries[#ui_entries + 1] = {
				left = x,
				top = y + math.floor((r.h - widget.h) / 2),
				ui = widget,
			}
			x = x + widget.w + hgap
		end
		y = y + r.h + vgap
	end
	return y - vgap
end

--- Prefer the topmost-drawn focusable widget for mouse events.  The stock
-- Dialog scans front-to-back, so a background widget can steal clicks from a
-- button drawn over it.
function _M:mouseEvent(button, x, y, xrel, yrel, bx, by, event)
	for i = #self.uis, 1, -1 do
		local ui = self.uis[i]
		if not ui.hidden and (ui.ui.can_focus or ui.ui.can_focus_mouse)
			and bx >= ui.x and bx <= ui.x + ui.ui.w
			and by >= ui.y and by <= ui.y + ui.ui.h then
			self:setFocus(i, "mouse")
			ui.ui.mouse:delegate(button, bx, by, xrel, yrel, bx, by, event)
			return
		end
	end
	self:no_focus()
end

function _M:init(game)
	Dialog.init(self, Config.DIALOG_TITLE, 620, 420)

	local content_left = 10
	local content_w = self.iw - 20
	local section_gap = 12
	local row_gap = 8

	self.saved_entries = {}
	self.saved_name = nil
	self.saved_sig = nil
	self.name_input = ""
	self.pending_overwrite = nil
	self.pending_delete = nil
	self.history_entries = {}

	self.c_help = Textzone.new{
		width = content_w,
		auto_height = true,
		can_focus = false,
		text = "#GOLD##{bold}#Click a stat button to snapshot your current outfit if needed and maximize that stat.#LAST##{normal}#\nNumbers show current -> estimated total. Revert restores the latest snapshot; Older/Oldest restore earlier outfits.",
	}

	self.stat_buttons = {}
	for i, def in ipairs(Config.STAT_BUTTONS or {}) do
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
	end

	self.c_history_label = Textzone.new{
		auto_width = true,
		auto_height = true,
		can_focus = false,
		text = "#GOLD##{bold}#Outfits:#{normal}#",
	}

	self.c_revert = Button.new{
		text = "Revert",
		fct = function() self:doRevert() end,
	}

	self.history_buttons = {}
	for i = 1, Config.STACK_SIZE or 3 do
		local index = i
		local button = Button.new{
			width = 96,
			text = history_label(i, nil),
			fct = function() self:doRestoreHistory(index) end,
		}
		self.history_buttons[i] = button
	end

	self.c_status = Textzone.new{
		width = content_w,
		height = math.max(44, self.font_h * 3 + 4),
		has_box = true,
		can_focus = false,
		text = "Pick a stat to maximize. Clicking a stat again while still in a generated outfit swaps from the same snapshot.",
	}

	self.c_saved_label = Textzone.new{
		auto_width = true,
		auto_height = true,
		can_focus = false,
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

	local ui_entries = {}
	local y = 8

	-- Help text: auto_height means the next section starts below its actual
	-- wrapped height instead of a hardcoded offset.
	ui_entries[#ui_entries + 1] = { left = content_left, top = y, ui = self.c_help }
	y = y + self.c_help.h + section_gap

	-- Stat grid: measure real widget widths and let estimates reserve enough
	-- room per column; fall back to fewer columns when fonts are large.
	local stat_button_w, stat_button_h, estimate_h = 0, 0, 0
	for _, entry in ipairs(self.stat_buttons) do
		stat_button_w = math.max(stat_button_w, entry.button.w)
		stat_button_h = math.max(stat_button_h, entry.button.h)
		estimate_h = math.max(estimate_h, entry.estimate.h)
	end
	local estimate_reserve_w = 0
	if self.font and self.font.size then
		local ew, eh = self.font:size("* 9999 -> 9999")
		estimate_reserve_w = ew or 0
		estimate_h = math.max(estimate_h, eh or 0)
	end
	local col_gap = 10
	local est_gap = 8
	local col_count = math.min(3, math.max(1, #self.stat_buttons))
	while col_count > 1 do
		local col_w = math.floor((content_w - (col_count - 1) * col_gap) / col_count)
		if col_w >= stat_button_w + est_gap + estimate_reserve_w then break end
		col_count = col_count - 1
	end
	local stat_col_w = math.floor((content_w - (col_count - 1) * col_gap) / col_count)
	local stat_row_h = math.max(stat_button_h, estimate_h)
	local stat_rows = math.ceil(#self.stat_buttons / col_count)
	for i, entry in ipairs(self.stat_buttons) do
		local col = (i - 1) % col_count
		local row = math.floor((i - 1) / col_count)
		local cell_x = content_left + col * (stat_col_w + col_gap)
		local cell_y = y + row * (stat_row_h + row_gap)
		ui_entries[#ui_entries + 1] = { left = cell_x, top = cell_y, ui = entry.button }
		local estimate_top = cell_y + math.max(0, math.floor((stat_button_h - entry.estimate.h) / 2))
		ui_entries[#ui_entries + 1] = {
			left = cell_x + stat_button_w + est_gap,
			top = estimate_top,
			ui = entry.estimate,
		}
	end
	y = y + stat_rows * stat_row_h + (stat_rows - 1) * row_gap + section_gap

	local outfit_widgets = { self.c_history_label, self.c_revert }
	for _, button in ipairs(self.history_buttons) do
		outfit_widgets[#outfit_widgets + 1] = button
	end
	y = append_flow(ui_entries, outfit_widgets, content_left, y, content_w, 8, 8) + section_gap

	ui_entries[#ui_entries + 1] = { left = content_left, top = y, ui = self.c_status }
	local status_bottom = y + self.c_status.h
	if self.c_status.frame and self.c_status.frame.b2 then
		status_bottom = status_bottom + self.c_status.frame.b2.h
	end
	y = status_bottom + section_gap

	y = append_flow(ui_entries, { self.c_saved_label, self.c_saved }, content_left, y, content_w, 8, 6) + section_gap

	ui_entries[#ui_entries + 1] = { left = content_left, top = y, ui = self.c_name }
	y = y + self.c_name.h + section_gap

	local action_widgets = {
		self.c_save_loadout,
		self.c_apply_loadout,
		self.c_rename_loadout,
		self.c_delete_loadout,
	}
	y = append_flow(ui_entries, action_widgets, content_left, y, content_w, 10, 8) + section_gap

	ui_entries[#ui_entries + 1] = { right = content_left, top = y, ui = self.c_close }
	local content_bottom = y + self.c_close.h
	local needed_h = math.ceil(self.iy + content_bottom + 18)
	self:resize(self.w, math.max(420, needed_h), true)
	self:loadUI(ui_entries)
	self:setupUI(false, false)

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
			local display = entries
			if #display == 0 then
				display = { { name = "(no saved loadouts)" } }
			end
			self.c_saved.list = display
			cl.list = display
			cl:generate()
			self.saved_sig = sig
		end
		cl.sel = #entries > 0 and find_saved_index(entries, self.saved_name) or 1
		local max_display = cl.max_display or #entries
		if max_display > 0 and #entries > 0 then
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
