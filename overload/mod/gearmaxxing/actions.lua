-- Gearmaxxing -- thin orchestration layer for Snapshot, Maximize, Revert, and
-- metric selection.  UI-agnostic: the dialog (P5/P7) only calls these actions.
--
-- Public API:
--   Actions.state(actor)                  -> persisted actor.gearmaxxing table
--   Actions.has_snapshot(actor)           -> boolean
--   Actions.snapshot(actor, opts)         -> snapshot | nil, error
--   Actions.revert(actor, opts)           -> true | nil, error
--   Actions.maximize(actor, metric_id, opts) -> true, info | nil, error
--   Actions.select_stat(actor, metric_id, opts) -> true, info | nil, error
--   Actions.stat_estimates(actor, metric_ids) -> { [metric_id] = { current, estimated, ... } }
--   Actions.history(actor)                -> newest-first { {index, count, time, latest}, ... }
--   Actions.restore_snapshot(actor, index, opts) -> true | nil, error
--   Actions.set_metric(actor, metric_id, opts) -> boolean
--   Actions.loadouts(actor)                -> sorted { {name, count}, ... }
--   Actions.save_loadout(actor, name, opts) -> true, info | nil, error
--   Actions.apply_loadout(actor, name, opts) -> true, info | nil, error
--   Actions.rename_loadout(actor, old_name, new_name, opts) -> true, info | nil, error
--   Actions.delete_loadout(actor, name, opts) -> true | nil, error
--   Actions.normalize_loadout_name(name)   -> clean_name | nil, error
--
-- `opts.log` overrides game.logPlayer.  Revert, Maximize, and saved-loadout
-- Apply reuse the P3 swap engine; this module never moves items itself and
-- never re-enables sustains.  Saved loadouts live directly in
-- `actor.gearmaxxing.loadouts[name]` using the same snapshot shape as Revert.

local Config = require "mod.gearmaxxing.config"
local Loadout = require "mod.gearmaxxing.loadout"
local Metric = require "mod.gearmaxxing.metric"
local Swap = require "mod.gearmaxxing.swap"

local Actions = {}

local DEFAULT_METRIC = Metric.DEFAULT_ID or "stat:str"
local MAX_LOADOUT_NAME_LENGTH = 40
local STACK_SIZE = Config.STACK_SIZE or 3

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

-- Trim outer whitespace and reject empty, overlong, or control-character
-- names.  Saved loadout names are Lua table keys, so no further escaping is
-- needed; UI text is formatted separately.
function Actions.normalize_loadout_name(name)
	if type(name) ~= "string" then return nil, "invalid name" end
	local clean = name:match("^%s*(.-)%s*$")
	if clean == "" then return nil, "empty name" end
	if #clean > MAX_LOADOUT_NAME_LENGTH then return nil, "name too long" end
	if clean:find("[%c]") then return nil, "invalid name" end
	return clean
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

local function count_word(count)
	return count == 1 and "" or "s"
end

--- Keep the legacy single-snapshot fields mirroring the top of the stack.
local function sync_latest_snapshot(state)
	local top = state.history and state.history[1]
	local snapshot = top and top.snapshot or nil
	state.snapshot = snapshot
	state.snapshot_time = top and top.time or nil
	state.weapon_set = snapshot and snapshot.weapon_set or nil
end

--- Push a snapshot onto the newest-first history stack (capped at STACK_SIZE).
-- Returns true if a new entry was added, false if it matched the current top
-- and the top was simply refreshed.
local function push_history(state, snapshot, now)
	now = now or os.time()
	local history = state.history
	local top = history[1]
	if top and type(top.snapshot) == "table"
		and Loadout.fingerprint_snapshot(top.snapshot) == Loadout.fingerprint_snapshot(snapshot) then
		top.snapshot = snapshot
		top.time = now
		sync_latest_snapshot(state)
		return false
	end
	table.insert(history, 1, { snapshot = snapshot, time = now })
	while #history > STACK_SIZE do table.remove(history) end
	sync_latest_snapshot(state)
	return true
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
			history = {},
			active_metric = nil,
			active_fingerprint = nil,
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

	if type(state.history) ~= "table" then state.history = {} end
	-- Migrate a pre-stack single snapshot into history[1].
	if #state.history == 0 and type(state.snapshot) == "table" then
		state.history[1] = { snapshot = state.snapshot, time = state.snapshot_time }
	end
	while #state.history > STACK_SIZE do table.remove(state.history) end
	if #state.history > 0 and type(state.history[1]) == "table" then
		sync_latest_snapshot(state)
	end
	return state
end

--- True once a snapshot has been taken (an empty snapshot is still valid).
function Actions.has_snapshot(actor)
	if type(actor) ~= "table" then return false end
	local state = actor.gearmaxxing
	return type(state) == "table" and type(state.snapshot) == "table"
end

--- Save the current worn + QS loadout onto the snapshot stack.  Explicit
--- snapshots clear "active stat result" tracking because the current outfit is
--- now the baseline.
function Actions.snapshot(actor, opts)
	opts = opts or {}
	local log = make_log(actor, opts)
	if not actor then
		log("Gearmaxxing: there is no character to snapshot.")
		return nil, "no actor"
	end

	local state = Actions.state(actor)
	local snapshot = Loadout.snapshot(actor)
	push_history(state, snapshot, os.time())
	state.active_metric = nil
	state.active_fingerprint = nil

	local count = count_items(snapshot)
	log(("Gearmaxxing: snapshot saved (%d worn/stored item%s)."):format(
		count, count_word(count)))
	return snapshot
end

--- Metadata for the snapshot stack, newest first.
function Actions.history(actor)
	local state = Actions.state(actor)
	local list = {}
	for _, entry in ipairs(state and state.history or {}) do
		local snapshot = type(entry) == "table" and entry.snapshot or nil
		if type(snapshot) == "table" then
			local index = #list + 1
			list[index] = {
				index = index,
				count = count_items(snapshot),
				time = entry.time,
				latest = index == 1,
				fingerprint = Loadout.fingerprint_snapshot(snapshot),
			}
		end
	end
	return list
end

--- Restore a snapshot-stack entry.  Index 1 = latest; 2/3 = older.  Restoring
-- an older entry moves it to the top (MRU) so repeated stat clicks do not
-- snapshot the same outfit twice.  Missing/stale objects are dropped by
-- Loadout.validate first; strict mode rolls back on placement failure.
function Actions.restore_snapshot(actor, index, opts)
	opts = opts or {}
	local log = make_log(actor, opts)
	if not actor then
		log("Gearmaxxing: there is no character to restore a snapshot for.")
		return nil, "no actor"
	end

	local state = Actions.state(actor)
	index = tonumber(index) or 1
	if index < 1 or index ~= math.floor(index) then
		log("Gearmaxxing: invalid snapshot index.")
		return nil, "invalid index"
	end
	local entry = state.history[index]
	local snapshot = type(entry) == "table" and entry.snapshot or nil
	if type(snapshot) ~= "table" then
		log(index == 1 and "Gearmaxxing: Snapshot first." or "Gearmaxxing: no snapshot in that slot.")
		return nil, "no snapshot"
	end

	local target = copy_target(snapshot)
	if target.weapon_set == nil then target.weapon_set = state.weapon_set end
	Loadout.validate(target, actor, { log = log })

	local count = count_items(target)
	local ok, err = Swap.swap(actor, target, {
		strict = true,
		metric_id = state.metric,
		log = log,
	})
	if not ok then
		local verb = index == 1 and "revert" or "restore"
		log(("Gearmaxxing: %s failed (%s)."):format(verb, tostring(err)))
		return nil, err
	end

	if index > 1 then
		table.remove(state.history, index)
		table.insert(state.history, 1, entry)
	end
	sync_latest_snapshot(state)
	state.active_metric = nil
	state.active_fingerprint = nil

	if index == 1 then
		log(("Gearmaxxing: reverted to snapshot (%d item%s restored)."):format(
			count, count_word(count)))
	else
		log(("Gearmaxxing: restored older snapshot (%d item%s restored)."):format(
			count, count_word(count)))
	end
	return true
end

--- Restore the latest snapshot through the P3 swap engine.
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
	return Actions.restore_snapshot(actor, 1, opts)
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
	state.active_metric = metric.id
	state.active_fingerprint = Loadout.fingerprint(actor)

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

--- One-click stat action: snapshot current manual outfit if needed, then
-- maximize `metric_id`.  If the current loadout is the result of a previous
-- stat click (exact worn/QS fingerprint), the existing snapshot stays the
-- baseline and no new history entry is pushed.  If it matches the latest
-- snapshot already, that snapshot is reused; otherwise current outfit is
-- pushed onto the stack first.
function Actions.select_stat(actor, metric_id, opts)
	opts = opts or {}
	local log = make_log(actor, opts)
	if not actor then
		log("Gearmaxxing: there is no character to maximize.")
		return nil, "no actor"
	end
	local metric = metric_id and Metric.get(metric_id)
	if not metric then
		log(("Gearmaxxing: unknown metric %s."):format(tostring(metric_id)))
		return nil, "unknown metric"
	end
	if not metric.additive then
		log(("Gearmaxxing: %s is not supported in v1."):format(metric_label(metric)))
		return nil, "unsupported metric"
	end

	local state = Actions.state(actor)
	local current_fp = Loadout.fingerprint(actor)
	local active = state.active_fingerprint ~= nil
		and state.active_fingerprint == current_fp
	local top = state.history[1]
	local top_fp = top and type(top.snapshot) == "table"
		and Loadout.fingerprint_snapshot(top.snapshot) or nil

	local pushed = false
	local saved_history, saved_fields
	local function remember_state()
		saved_history = {}
		for i, entry in ipairs(state.history) do saved_history[i] = entry end
		saved_fields = {
			snapshot = state.snapshot,
			snapshot_time = state.snapshot_time,
			weapon_set = state.weapon_set,
			metric = state.metric,
			stat = state.stat,
			active_metric = state.active_metric,
			active_fingerprint = state.active_fingerprint,
		}
	end
	local function restore_state()
		if not saved_fields then return end
		for i = #state.history, 1, -1 do state.history[i] = nil end
		for i, entry in ipairs(saved_history) do state.history[i] = entry end
		for k, v in pairs(saved_fields) do state[k] = v end
	end

	if not top or (not active and top_fp ~= current_fp) then
		remember_state()
		local snap = Loadout.snapshot(actor)
		pushed = push_history(state, snap, os.time())
		if pushed then
			log("Gearmaxxing: saved current outfit to snapshot stack.")
		end
	end

	local ok, info = Actions.maximize(actor, metric_id, opts)
	if not ok then
		if pushed then restore_state() end
		return nil, info
	end
	info = type(info) == "table" and info or {}
	info.snapshot_pushed = pushed
	info.reused_snapshot = not pushed
	return true, info
end

--- Estimated current and post-Maximize totals for stat metrics.  Returns a
-- map keyed by metric id: { current, base, target_bonus, estimated }.
function Actions.stat_estimates(actor, metric_ids, opts)
	local out = {}
	for _, metric_id in ipairs(metric_ids or {}) do
		local metric = Metric.get(metric_id)
		if metric and metric.additive then
			local current = Metric.current(actor, metric_id)
			local current_bonus = actor and applied_gear_bonus(actor, metric_id) or 0
			local base = type(current) == "number" and (current - current_bonus) or 0
			local target, info = Loadout.select_target(actor, metric_id, {
				log = function() end,
				pair_candidates = opts and opts.pair_candidates or nil,
				max_set_seeds = opts and opts.max_set_seeds or nil,
				max_iterations = opts and opts.max_iterations or nil,
			})
			local target_bonus = target and type(info) == "table" and info.score or nil
			out[metric_id] = {
				current = type(current) == "number" and current or nil,
				base = base,
				target_bonus = target_bonus,
				estimated = type(target_bonus) == "number" and (base + target_bonus) or nil,
			}
		end
	end
	return out
end

--- Sorted summary of saved named loadouts.  Entries are plain metadata; the
-- underlying snapshots stay in `state.loadouts[name]`.
function Actions.loadouts(actor)
	local state = Actions.state(actor)
	local list = {}
	for name, snapshot in pairs(state and state.loadouts or {}) do
		if type(name) == "string" and type(snapshot) == "table" then
			list[#list + 1] = { name = name, count = count_items(snapshot) }
		end
	end
	table.sort(list, function(a, b) return a.name < b.name end)
	return list
end

--- Save the current worn + QS loadout under a name.  Overwrites an existing
-- loadout of the same name (the dialog asks for confirmation first).
function Actions.save_loadout(actor, name, opts)
	opts = opts or {}
	local log = make_log(actor, opts)
	if not actor then
		log("Gearmaxxing: there is no character to save a loadout for.")
		return nil, "no actor"
	end

	local clean, name_err = Actions.normalize_loadout_name(name)
	if not clean then
		log(("Gearmaxxing: invalid loadout name (%s)."):format(tostring(name_err)))
		return nil, name_err
	end

	local state = Actions.state(actor)
	local overwritten = state.loadouts[clean] ~= nil
	local snapshot = Loadout.snapshot(actor)
	state.loadouts[clean] = snapshot

	local count = count_items(snapshot)
	log(("Gearmaxxing: %s loadout '%s' (%d item%s)."):format(
		overwritten and "overwrote" or "saved", clean,
		count, count == 1 and "" or "s"))
	return true, { name = clean, count = count, overwritten = overwritten }
end

--- Apply a saved named loadout through the swap engine.  Stale objects are
-- dropped with a log line first; strict mode rolls back on placement failure.
function Actions.apply_loadout(actor, name, opts)
	opts = opts or {}
	local log = make_log(actor, opts)
	if not actor then
		log("Gearmaxxing: there is no character to apply a loadout to.")
		return nil, "no actor"
	end

	local clean, name_err = Actions.normalize_loadout_name(name)
	if not clean then
		log(("Gearmaxxing: invalid loadout name (%s)."):format(tostring(name_err)))
		return nil, name_err
	end

	local state = Actions.state(actor)
	local saved = state.loadouts[clean]
	if type(saved) ~= "table" then
		log(("Gearmaxxing: no saved loadout named '%s'."):format(clean))
		return nil, "unknown loadout"
	end

	local target = copy_target(saved)
	Loadout.validate(target, actor, { log = log })

	local count = count_items(target)
	local ok, err = Swap.swap(actor, target, {
		strict = true,
		metric_id = state.metric,
		log = log,
	})
	if not ok then
		log(("Gearmaxxing: applying loadout '%s' failed (%s)."):format(
			clean, tostring(err)))
		return nil, err
	end

	state.active_metric = nil
	state.active_fingerprint = nil
	log(("Gearmaxxing: applied loadout '%s' (%d item%s restored)."):format(
		clean, count, count == 1 and "" or "s"))
	return true, { name = clean, restored = count }
end

--- Rename a saved loadout without touching the current gear or item refs.
function Actions.rename_loadout(actor, old_name, new_name, opts)
	opts = opts or {}
	local log = make_log(actor, opts)
	if not actor then
		log("Gearmaxxing: there is no character to rename a loadout for.")
		return nil, "no actor"
	end

	local old_clean, old_err = Actions.normalize_loadout_name(old_name)
	if not old_clean then
		log(("Gearmaxxing: invalid loadout name (%s)."):format(tostring(old_err)))
		return nil, old_err
	end
	local new_clean, new_err = Actions.normalize_loadout_name(new_name)
	if not new_clean then
		log(("Gearmaxxing: invalid loadout name (%s)."):format(tostring(new_err)))
		return nil, new_err
	end

	local state = Actions.state(actor)
	if type(state.loadouts[old_clean]) ~= "table" then
		log(("Gearmaxxing: no saved loadout named '%s'."):format(old_clean))
		return nil, "unknown loadout"
	end
	if old_clean == new_clean then
		return true, { name = new_clean, old_name = old_clean, unchanged = true }
	end
	if state.loadouts[new_clean] ~= nil then
		log(("Gearmaxxing: loadout '%s' already exists."):format(new_clean))
		return nil, "name exists"
	end

	state.loadouts[new_clean] = state.loadouts[old_clean]
	state.loadouts[old_clean] = nil
	log(("Gearmaxxing: renamed loadout '%s' to '%s'."):format(old_clean, new_clean))
	return true, { name = new_clean, old_name = old_clean }
end

--- Delete a saved loadout entry.  Carried gear is untouched.
function Actions.delete_loadout(actor, name, opts)
	opts = opts or {}
	local log = make_log(actor, opts)
	if not actor then
		log("Gearmaxxing: there is no character to delete a loadout for.")
		return nil, "no actor"
	end

	local clean, name_err = Actions.normalize_loadout_name(name)
	if not clean then
		log(("Gearmaxxing: invalid loadout name (%s)."):format(tostring(name_err)))
		return nil, name_err
	end

	local state = Actions.state(actor)
	if type(state.loadouts[clean]) ~= "table" then
		log(("Gearmaxxing: no saved loadout named '%s'."):format(clean))
		return nil, "unknown loadout"
	end
	state.loadouts[clean] = nil
	log(("Gearmaxxing: deleted loadout '%s'."):format(clean))
	return true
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
