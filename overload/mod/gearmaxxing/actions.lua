-- Gearmaxxing -- thin orchestration layer for Snapshot, Maximize, Revert, and
-- metric selection.  UI-agnostic: the dialog (P5/P7) only calls these actions.
--
-- Public API:
--   Actions.state(actor)                  -> persisted actor.gearmaxxing table
--   Actions.has_snapshot(actor)           -> boolean
--   Actions.snapshot(actor, opts)         -> snapshot | nil, error
--   Actions.revert(actor, opts)           -> true | nil, error
--   Actions.maximize(actor, metric_id, opts) -> true, info | nil, error
--   Actions.set_metric(actor, metric_id, opts) -> boolean
--
-- `opts.log` overrides game.logPlayer.  Revert and Maximize reuse the P3 swap
-- engine; this module never moves items itself and never re-enables sustains.

local Loadout = require "mod.gearmaxxing.loadout"
local Metric = require "mod.gearmaxxing.metric"
local Swap = require "mod.gearmaxxing.swap"

local Actions = {}

local DEFAULT_METRIC = Metric.DEFAULT_ID or "stat:str"

local function get_game()
	return rawget(_G, "game")
end

local function make_log(actor, opts)
	if opts and opts.log then
		return function(msg) opts.log(msg) end
	end
	return function(msg)
		local g = get_game()
		if not g then return end
		if actor and g.logPlayer then
			g:logPlayer(actor, msg)
		elseif g.log then
			g:log(msg)
		end
	end
end

local function count_items(target)
	local count = 0
	for inven_id, slots in pairs(target or {}) do
		if type(inven_id) == "number" and type(slots) == "table" then
			for _ in pairs(slots) do count = count + 1 end
		end
	end
	return count
end

-- Sum of the additive metric contribution from currently worn gear.  This is
-- the actual applied bonus after a non-strict swap may have dropped items,
-- unlike select_target's score for the intended loadout.
local function applied_gear_bonus(actor, metric_id)
	if not actor or not metric_id or not Metric.get(metric_id) then return nil end
	local ok_slots, slots = pcall(Loadout.slots, actor)
	if not ok_slots or type(slots) ~= "table" then return nil end
	local ok_snapshot, snapshot = pcall(Loadout.snapshot, actor)
	if not ok_snapshot or type(snapshot) ~= "table" then return nil end
	local total = 0
	for _, slot in ipairs(slots) do
		if slot.worn and slot.object then
			local ok, value = pcall(Metric.contribution, actor, slot.object, snapshot, metric_id)
			if not ok or type(value) ~= "number" then return nil end
			total = total + value
		end
	end
	return total
end

-- Copy so Loadout.validate can drop stale entries without damaging the stored
-- snapshot.  `weapon_set` is not a slot key; carry it over explicitly.
local function copy_target(target)
	local copy = {}
	for inven_id, slots in pairs(target or {}) do
		if type(inven_id) == "number" and type(slots) == "table" then
			local s = {}
			for index, o in pairs(slots) do s[index] = o end
			copy[inven_id] = s
		end
	end
	if target and target.weapon_set ~= nil then
		copy.weapon_set = target.weapon_set
	end
	return copy
end

local function metric_label(metric)
	return metric and (metric.label or metric.id) or "metric"
end

--- Lazily create and persist the per-character state table.  Existing fields
--- are preserved; only missing/invalid ones are filled with defaults.
function Actions.state(actor)
	if type(actor) ~= "table" then return nil end
	local state = actor.gearmaxxing
	if type(state) ~= "table" then
		state = {
			metric = DEFAULT_METRIC,
			stat = "str",
			snapshot = nil,
			snapshot_time = nil,
			weapon_set = nil,
			loadouts = {},
		}
		actor.gearmaxxing = state
		return state
	end

	if type(state.loadouts) ~= "table" then state.loadouts = {} end
	if type(state.metric) ~= "string" then state.metric = DEFAULT_METRIC end
	if state.stat == nil then
		local provider = Metric.get(state.metric)
		state.stat = provider and provider.stat or nil
	end
	return state
end

--- True once a snapshot has been taken (an empty snapshot is still valid).
function Actions.has_snapshot(actor)
	if type(actor) ~= "table" then return false end
	local state = actor.gearmaxxing
	return type(state) == "table" and type(state.snapshot) == "table"
end

--- Save the current worn + QS loadout as the snapshot, replacing any previous
--- one.  Logs the item count so the player notices the overwrite.
function Actions.snapshot(actor, opts)
	opts = opts or {}
	local log = make_log(actor, opts)
	if not actor then
		log("Gearmaxxing: there is no character to snapshot.")
		return nil, "no actor"
	end

	local state = Actions.state(actor)
	local snapshot = Loadout.snapshot(actor)
	state.snapshot = snapshot
	state.snapshot_time = os.time()
	state.weapon_set = snapshot.weapon_set

	local count = count_items(snapshot)
	log(("Gearmaxxing: snapshot saved (%d worn/stored item%s)."):format(
		count, count == 1 and "" or "s"))
	return snapshot
end

--- Restore the snapshot through the P3 swap engine.  Missing/stale objects are
--- dropped by Loadout.validate first; strict mode rolls back rather than
--- silently leaving a partial revert.
function Actions.revert(actor, opts)
	opts = opts or {}
	local log = make_log(actor, opts)
	if not actor then
		log("Gearmaxxing: there is no character to revert.")
		return nil, "no actor"
	end
	if not Actions.has_snapshot(actor) then
		log("Gearmaxxing: Snapshot first.")
		return nil, "no snapshot"
	end

	local state = Actions.state(actor)
	local target = copy_target(state.snapshot)
	if target.weapon_set == nil then target.weapon_set = state.weapon_set end

	Loadout.validate(target, actor, { log = log })

	local count = count_items(target)
	local ok, err = Swap.swap(actor, target, {
		strict = true,
		metric_id = state.metric,
		log = log,
	})
	if not ok then
		log(("Gearmaxxing: revert failed (%s)."):format(tostring(err)))
		return nil, err
	end

	log(("Gearmaxxing: reverted to snapshot (%d item%s restored)."):format(
		count, count == 1 and "" or "s"))
	return true
end

--- Select the best carried loadout for `metric_id` and apply it non-strictly
--- so an unfit candidate is dropped instead of aborting the whole swap.
-- A snapshot is required first: it is the rollback target if anything goes
-- wrong and the source for Revert afterwards.
function Actions.maximize(actor, metric_id, opts)
	opts = opts or {}
	local log = make_log(actor, opts)
	if not actor then
		log("Gearmaxxing: there is no character to maximize.")
		return nil, "no actor"
	end
	if not Actions.has_snapshot(actor) then
		log("Gearmaxxing: Snapshot first.")
		return nil, "no snapshot"
	end

	local state = Actions.state(actor)
	local id = metric_id or state.metric
	local metric = id and Metric.get(id)
	if not metric then
		log(("Gearmaxxing: unknown metric %s."):format(tostring(id)))
		return nil, "unknown metric"
	end
	if not metric.additive then
		log(("Gearmaxxing: %s is not supported in v1."):format(metric_label(metric)))
		return nil, "unsupported metric"
	end

	local target, info = Loadout.select_target(actor, metric.id, opts)
	if not target then
		log(("Gearmaxxing: cannot maximize %s (%s)."):format(
			metric_label(metric), tostring(info)))
		return nil, info
	end

	local ok, err = Swap.swap(actor, target, {
		strict = false,
		metric_id = metric.id,
		log = log,
	})
	if not ok then
		log(("Gearmaxxing: maximize failed (%s)."):format(tostring(err)))
		return nil, err
	end

	state.metric = metric.id
	state.stat = metric.stat

	-- select_target's score describes the intended loadout; non-strict mode may
	-- have dropped unfit items, so report the actual post-swap gear bonus.
	local applied = applied_gear_bonus(actor, metric.id)
	info = type(info) == "table" and info or {}
	info.target_score = info.score
	info.applied_score = applied

	local result = ("Gearmaxxing: maximized %s"):format(metric_label(metric))
	if type(applied) == "number" then
		result = result .. (" (gear bonus %s)"):format(tostring(applied))
	end
	log(result .. ".")
	return true, info
end

--- Validate and persist the selected metric.  Returns true/false for the UI.
function Actions.set_metric(actor, metric_id, opts)
	opts = opts or {}
	local log = make_log(actor, opts)
	if not actor then
		log("Gearmaxxing: there is no character to configure.")
		return false
	end

	local metric = metric_id and Metric.get(metric_id)
	if not metric then
		log(("Gearmaxxing: unknown metric %s."):format(tostring(metric_id)))
		return false
	end

	local state = Actions.state(actor)
	state.metric = metric.id
	state.stat = metric.stat
	log(("Gearmaxxing: metric set to %s."):format(metric_label(metric)))
	return true
end

return Actions
