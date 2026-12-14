-- Gearmaxxing -- dialog.
-- P5: metric selector, Snapshot/Maximize/Revert/Close, and a status zone.
-- All game work goes through mod.gearmaxxing.actions; this file only does UI.

require "engine.class"
local Dialog = require "engine.ui.Dialog"
local Button = require "engine.ui.Button"
local Textzone = require "engine.ui.Textzone"
local Dropdown = require "engine.ui.Dropdown"
local Config = require "mod.gearmaxxing.config"
local Actions = require "mod.gearmaxxing.actions"
local Metric = require "mod.gearmaxxing.metric"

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

function _M:init(game)
	Dialog.init(self, Config.DIALOG_TITLE, 520, 320)

	self.metric_entries = build_metric_entries(Metric.list())
	self.metric_id = self.metric_entries[1] and self.metric_entries[1].id or nil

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

	self.c_status = Textzone.new{
		width = self.iw - 20,
		height = self.ih - 105 - 45,
		has_box = true,
		text = "Choose a metric, then Snapshot. Maximize and Revert need a snapshot.",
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
		fct = function() game:unregisterDialog(self) end,
	}

	self:loadUI{
		{left = 10, top = 8, ui = self.c_info},
		{left = 10, top = 52, ui = self.c_metric_label},
		{left = 95, top = 48, ui = self.c_metric},
		{left = 10, top = 95, ui = self.c_status},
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
			game:unregisterDialog(self)
		end,
	}

	self:refreshState()
end

--- Keep the dropdown index aligned with the persisted metric.
function _M:syncMetricDropdown()
	if not self.c_metric or not self.c_metric.c_list then return end
	if self.metric_id then
		self.c_metric.c_list.sel = find_metric_index(self.metric_entries, self.metric_id)
	end
end

--- Rebuild the persistent metric/snapshot summary from actor state.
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

	self:syncMetricDropdown()
end

function _M:setStatus(text)
	self.c_status.text = tostring(text or "")
	self.c_status:generate()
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

function _M:doSnapshot()
	local p = current_player()
	if not p then
		self:setStatus("No living character.")
		return
	end

	local snapshot, err = Actions.snapshot(p)
	self:refreshState()
	if snapshot then
		local count = count_snapshot_items(snapshot)
		self:setStatus(("Snapshot saved (%d item%s)."):format(
			count, count == 1 and "" or "s"))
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

	local ok, err = Actions.revert(p)
	self:refreshState()
	if ok then
		self:setStatus("Reverted to snapshot.")
	else
		self:setStatus(("Revert failed: %s"):format(tostring(err or "unknown error")))
	end
end

return _M
