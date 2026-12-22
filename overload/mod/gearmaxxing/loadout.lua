-- Gearmaxxing -- loadout model: worn + QS slots, snapshots, candidate
-- enumeration, and v1 target selection.
--
-- All slot maps are keyed by `(inven_id, index)` in the public target shape:
--
--   { [inven_id] = { [index] = object }, weapon_set = actor.off_weapon_slots }
--
-- Only worn slots (`inven.worn == true`) and `QS_*` storage slots are part of
-- the model.  The main inventory and SWIFT_HANDS are never snapshot targets.
--
-- v1 target selection is additive-stat greedy plus mainhand/offhand pair
-- enumeration, coordinate ascent, distinct multi-index assignment, and set
-- seeding.  It does not wear, take off, or move anything; P3 owns that.

local Metric = require "mod.gearmaxxing.metric"
local Special = require "mod.gearmaxxing.special"

local Loadout = {}

local EPSILON = 1e-9

local function get_game()
	return rawget(_G, "game")
end

local function log_message(actor, opts, msg)
	if opts and opts.log then
		opts.log(msg)
		return
	end
	local g = get_game()
	if not g then return end
	if actor and g.logPlayer then
		g:logPlayer(actor, msg)
	elseif g.log then
		g:log(msg)
	end
end

local function copy_loadout(loadout)
	local copy = {}
	for inven_id, slots in pairs(loadout or {}) do
		local s = {}
		for index, o in pairs(slots) do s[index] = o end
		copy[inven_id] = s
	end
	return copy
end

local function get_slot(loadout, inven_id, index)
	local slots = loadout and loadout[inven_id]
	return slots and slots[index] or nil
end

local function set_slot(loadout, inven_id, index, object)
	local slots = loadout[inven_id]
	if object then
		if not slots then slots = {} loadout[inven_id] = slots end
		slots[index] = object
	elseif slots then
		slots[index] = nil
		if next(slots) == nil then loadout[inven_id] = nil end
	end
end

local function set_slot_on(slot, loadout, object)
	set_slot(loadout, slot.inven_id, slot.index, object)
end

local function get_slot_on(slot, loadout)
	return get_slot(loadout, slot.inven_id, slot.index)
end

local function remove_ref(loadout, object)
	if not object then return end
	for inven_id, slots in pairs(loadout) do
		for index, o in pairs(slots) do
			if o == object then set_slot(loadout, inven_id, index, nil) end
		end
	end
end

local function used_elsewhere(loadout, object, inven_id, index)
	if not object then return false end
	for iid, slots in pairs(loadout) do
		for idx, o in pairs(slots) do
			if o == object and not (iid == inven_id and idx == index) then return true end
		end
	end
	return false
end

--- True for `QS_MAINHAND`, `QS_OFFHAND`, `QS_PSIONIC_FOCUS`, `QS_QUIVER`.
function Loadout.is_storage_inven(inven)
	return not not (inven and inven.name and inven.name:sub(1, 3) == "QS_")
end

--- Every worn/storage slot, including empty indexes, in deterministic order.
-- Each entry: { inven_id, index, inven, object, worn, storage }.
function Loadout.slots(actor)
	local list = {}
	for inven_id, inven in pairs(actor and actor.inven or {}) do
		if type(inven_id) == "number" and inven and (inven.worn or Loadout.is_storage_inven(inven)) then
			local max = inven.max or #inven
			for index = 1, max do
				list[#list + 1] = {
					inven_id = inven_id,
					index = index,
					inven = inven,
					object = inven[index],
					worn = not not inven.worn,
					storage = not inven.worn,
				}
			end
		end
	end
	table.sort(list, function(a, b)
		local an, bn = a.inven.name or "", b.inven.name or ""
		if an ~= bn then return an < bn end
		return a.index < b.index
	end)
	return list
end

--- Occupied worn/storage slots only.
function Loadout.occupied_slots(actor)
	local out = {}
	for _, slot in ipairs(Loadout.slots(actor)) do
		if slot.object then out[#out + 1] = slot end
	end
	return out
end

--- Snapshot the current worn + QS loadout.
-- `weapon_set` mirrors `actor.off_weapon_slots` for Revert's display flag.
function Loadout.snapshot(actor)
	local snapshot = { weapon_set = actor.off_weapon_slots }
	for _, slot in ipairs(Loadout.slots(actor)) do
		if slot.object then set_slot_on(slot, snapshot, slot.object) end
	end
	return snapshot
end

local function fingerprint_object(o)
	if type(o) ~= "table" then return "" end
	if o.uid ~= nil then return "u:" .. tostring(o.uid) end
	-- Fallback for test/mock objects without engine uid.  Table addresses are
	-- stable within a session; across save/load missing uid simply makes the
	-- active-result check fail safely (treated as a manual outfit change).
	return "i:" .. tostring(Special.identity(o)) .. ":" .. tostring(o)
end

local function fingerprint_parts(parts, weapon_set)
	table.sort(parts)
	parts[#parts + 1] = "ws=" .. (weapon_set and "1" or "0")
	return table.concat(parts, "|")
end

--- Exact equipped + QS storage fingerprint for detecting whether the player
-- has manually changed the outfit since a stat button was pressed.
function Loadout.fingerprint(actor)
	local parts = {}
	for _, slot in ipairs(Loadout.slots(actor)) do
		if slot.object then
			parts[#parts + 1] = ("%d:%d=%s"):format(
				slot.inven_id, slot.index, fingerprint_object(slot.object))
		end
	end
	return fingerprint_parts(parts, actor and actor.off_weapon_slots)
end

--- Fingerprint of a snapshot map using the same encoding as
-- `Loadout.fingerprint(actor)`.  Used to avoid pushing duplicate outfits onto
-- the snapshot stack after Revert/history restore.
function Loadout.fingerprint_snapshot(snapshot)
	local parts = {}
	for inven_id, slots in pairs(snapshot or {}) do
		if type(inven_id) == "number" and type(slots) == "table" then
			for index, object in pairs(slots) do
				if type(object) == "table" then
					parts[#parts + 1] = ("%d:%s=%s"):format(
						inven_id, tostring(index), fingerprint_object(object))
				end
			end
		end
	end
	return fingerprint_parts(parts, snapshot and snapshot.weapon_set)
end

local function present_in_inventory(actor, object)
	if not actor then return true end
	if actor.searchAllInventories then
		return actor:searchAllInventories(object) ~= nil
	end
	for _, inven in pairs(actor.inven or {}) do
		for _, o in ipairs(inven) do
			if o == object then return true end
		end
	end
	return false
end

--- Drop snapshot/loadout objects that no longer exist or are not carried.
-- Mutates and returns `target`; `weapon_set` (if present) is preserved.
-- Logs one line total, via `opts.log` or game.logPlayer.
function Loadout.validate(target, actor, opts)
	if type(target) ~= "table" then return target, 0 end
	local removed = 0
	for inven_id, slots in pairs(target) do
		if type(inven_id) == "number" and type(slots) == "table" then
			for index, object in pairs(slots) do
				if object == false then
					slots[index] = nil -- explicit empty target entry
				else
					-- Do not use game:hasEntity here: ordinary objects report
					-- canAct() == false, so the engine never registers them and
					-- hasEntity() is nil for perfectly valid carried items.
					-- present_in_inventory is the correct liveness test.
					local keep = type(object) == "table"
					if keep and object.__transmo then keep = false end
					if keep and not present_in_inventory(actor, object) then keep = false end
					if not keep then
						slots[index] = nil
						removed = removed + 1
					end
				end
			end
			if next(slots) == nil then target[inven_id] = nil end
		end
	end
	if removed > 0 then
		log_message(actor, opts, ("Gearmaxxing: dropped %d stored item%s that no longer exist."):format(
			removed, removed == 1 and "" or "s"))
	end
	return target, removed
end

--- Verify that no object reference appears twice in a target/snapshot.
-- Returns true/false; logs once instead of crashing the game.
function Loadout.assert_unique(target, actor, opts)
	local seen = {}
	for inven_id, slots in pairs(target or {}) do
		if type(inven_id) == "number" and type(slots) == "table" then
			for _, object in pairs(slots) do
				if object then
					if seen[object] then
						log_message(actor, opts, "Gearmaxxing: internal error: duplicate object in target.")
						return false
					end
					seen[object] = true
				end
			end
		end
	end
	return true
end

-- Deterministic pool order; identity is stable across locales for artifacts.
local function sort_pool(pool)
	table.sort(pool, function(a, b)
		local ai, bi = tostring(Special.identity(a)), tostring(Special.identity(b))
		if ai ~= bi then return ai < bi end
		return tostring(a.name or "") < tostring(b.name or "")
	end)
	return pool
end

--- Candidate objects from the main inventory plus all QS_* storage slots.
-- Excludes `__transmo` items.  SWIFT_HANDS is deliberately not scanned.
function Loadout.candidates(actor)
	local out, seen = {}, {}
	local function add(o)
		if type(o) ~= "table" or seen[o] or o.__transmo then return end
		seen[o] = true
		out[#out + 1] = o
	end

	if actor and actor.getInven and actor.INVEN_INVEN then
		local main = actor:getInven(actor.INVEN_INVEN)
		if main then for _, o in ipairs(main) do add(o) end end
	end
	for inven_id, inven in pairs(actor and actor.inven or {}) do
		if type(inven_id) == "number" and Loadout.is_storage_inven(inven) then
			for _, o in ipairs(inven) do add(o) end
		end
	end
	return sort_pool(out)
end

--- Type-level slot compatibility.  Does not check requirements: an item may
--- only become wearable after other target items are equipped, so final
--- validation (P3) is authoritative.  PSIONIC_FOCUS intentionally accepts any
--- carried weapon or gem (Telekinetic Grasp).
function Loadout.fits_slot(actor, item, inven)
	if type(item) ~= "table" or not inven then return false end
	local name = inven.name
	if name == "PSIONIC_FOCUS" then
		return item.type == "weapon" or item.type == "gem"
	end
	local offslot = item.offslot
	if actor and actor.getObjectOffslot then offslot = actor:getObjectOffslot(item) end
	return item.slot == name or offslot == name
end

-- Higher score wins.  On ties: current slot occupant, then an item already
-- worn, then higher material_level, then alphabetical identity.
local function is_better(candidate, best, candidate_score, best_score, current, worn_now)
	if candidate == best then return false end
	if candidate_score > best_score + EPSILON then return true end
	if candidate_score < best_score - EPSILON then return false end
	if candidate == current then return true end
	if best == current then return false end
	if not candidate then return false end
	if not best then return true end

	local cw = worn_now[candidate] and 1 or 0
	local bw = worn_now[best] and 1 or 0
	if cw ~= bw then return cw > bw end

	local cm, bm = candidate.material_level or 0, best.material_level or 0
	if cm ~= bm then return cm > bm end
	return tostring(Special.identity(candidate)) < tostring(Special.identity(best))
end

local function pair_key(pair)
	local mh = pair.mh and tostring(Special.identity(pair.mh)) or ""
	local oh = pair.oh and tostring(Special.identity(pair.oh)) or ""
	return mh .. "|" .. oh
end

local function pair_material(pair)
	return (pair.mh and pair.mh.material_level or 0) + (pair.oh and pair.oh.material_level or 0)
end

local function pair_is_better(candidate, best, candidate_score, best_score, current)
	if candidate_score > best_score + EPSILON then return true end
	if candidate_score < best_score - EPSILON then return false end
	local cand_is_current = candidate.mh == current.mh and candidate.oh == current.oh
	local best_is_current = best.mh == current.mh and best.oh == current.oh
	if cand_is_current then return true end
	if best_is_current then return false end
	local cm, bm = pair_material(candidate), pair_material(best)
	if cm ~= bm then return cm > bm end
	return pair_key(candidate) < pair_key(best)
end

-- Mirrors swap.pair_conflict: an item's slot_forbid may be waived by actor
-- talents (Ogre allow_mainhand_2h_in_1h), so ask the actor when it can.  A
-- two-hander alone in the mainhand is always legal; only the pair is blocked.
local function legal_pair(actor, main_slot, off_slot, mh, oh)
	if not main_slot then return not mh and not oh end
	if not off_slot and oh then return false end
	local function forbidden(o, inven_id, other, present)
		if not present then return false end
		if o and o.slot_forbid == other then
			if not (actor and actor.slotForbidCheck) then return true end
			return actor:slotForbidCheck(o, inven_id) and true or false
		end
		return false
	end
	return not forbidden(mh, actor and actor.INVEN_MAINHAND, "OFFHAND", oh ~= nil)
		and not forbidden(oh, actor and actor.INVEN_OFFHAND, "MAINHAND", mh ~= nil)
end

local function rank_pair_candidates(actor, pool, inven, metric_id, opts, current)
	local limit = opts.pair_candidates or 6
	local scored = {}
	for _, o in ipairs(pool) do
		if Loadout.fits_slot(actor, o, inven) and o ~= current then
			scored[#scored + 1] = {
				object = o,
				score = Metric.contribution(actor, o, {}, metric_id),
			}
		end
	end
	table.sort(scored, function(a, b)
		if a.score ~= b.score then return a.score > b.score end
		return tostring(Special.identity(a.object)) < tostring(Special.identity(b.object))
	end)

	local out = { false } -- empty candidate
	local seen = {}
	for i = 1, math.min(#scored, limit) do
		out[#out + 1] = scored[i].object
		seen[scored[i].object] = true
	end
	if current and not seen[current] then out[#out + 1] = current end
	return out
end

-- Best candidate matching `pred`, for explicitly covering the best two-hander
-- and best one-hander even when more than `pair_candidates` items outrank them.
local function best_pair_candidate(actor, pool, inven, metric_id, pred)
	local best, best_score
	for _, o in ipairs(pool) do
		if Loadout.fits_slot(actor, o, inven) and pred(o) then
			local score = Metric.contribution(actor, o, {}, metric_id)
			if not best
				or score > best_score + EPSILON
				or (math.abs(score - best_score) <= EPSILON
					and tostring(Special.identity(o)) < tostring(Special.identity(best))) then
				best, best_score = o, score
			end
		end
	end
	return best
end

-- Convert a set_list definition to a list of condition-lists.
local function set_lists_of(item, actor)
	local set_list = item.set_list
	if type(set_list) == "function" then
		local ok, result = pcall(set_list, item, actor, nil)
		if ok then set_list = result end
	end
	if type(set_list) ~= "table" then return {} end
	if set_list.multiple then
		local out = {}
		for key, value in pairs(set_list) do
			if key ~= "multiple" and type(value) == "table" then out[#out + 1] = value end
		end
		return out
	end
	return { set_list }
end

local function find_in_pool(pool, prop, value)
	for _, o in ipairs(pool) do
		if o[prop] == value then return o end
	end
end

local function force_piece(loadout, actor, piece)
	if type(piece.slot) ~= "string" then return false end
	local inven_id = actor["INVEN_" .. piece.slot]
	if not inven_id then return false end
	local inven = actor.getInven and actor:getInven(inven_id)
	if not inven or not inven.worn then return false end

	remove_ref(loadout, piece)
	local max = inven.max or 1
	for index = 1, max do
		if not get_slot(loadout, inven_id, index) then
			set_slot(loadout, inven_id, index, piece)
			return true
		end
	end
	set_slot(loadout, inven_id, 1, piece)
	return true
end

-- Stat order from special.lua; used only to rank set seeds.
local SET_STAT_NAMES = { "str", "dex", "mag", "wil", "cun", "con", "lck" }

-- Total absolute base stats carried by a set's pieces.  Stat-bearing sets are
-- tried before low-value/cosmetic ones when `max_seeds` is small.
local function set_stat_weight(pieces)
	local total = 0
	for _, piece in ipairs(pieces) do
		for _, stat in ipairs(SET_STAT_NAMES) do
			total = total + math.abs(Special.raw_stat(piece, stat))
		end
	end
	return total
end

--- Build candidate loadouts seeded with every complete known set found in the
--- pool.  Coordinate ascent alone can get stuck when one set piece is worse
--- than a non-set alternative but the completed set is better (Kroltar,
--- Eternal Night).  Complete sets are ranked by stat weight before the
--- `max_seeds` cap so a low-value set cannot crowd out a stat-bearing one.
local function build_set_seeds(actor, pool, base, max_seeds)
	local specs, seen_sets = {}, {}
	for _, item in ipairs(pool) do
		for _, conditions in ipairs(set_lists_of(item, actor)) do
			local pieces, complete = { item }, true
			for _, condition in ipairs(conditions) do
				if type(condition) ~= "table" then
					complete = false
					break
				end
				local partner = find_in_pool(pool, condition[1], condition[2])
				if not partner then
					complete = false
					break
				end
				pieces[#pieces + 1] = partner
			end
			if complete and #pieces > 1 then
				local ids = {}
				for _, piece in ipairs(pieces) do ids[#ids + 1] = tostring(Special.identity(piece)) end
				table.sort(ids)
				local key = table.concat(ids, "|")
				if not seen_sets[key] then
					seen_sets[key] = true
					specs[#specs + 1] = {
						pieces = pieces,
						key = key,
						weight = set_stat_weight(pieces),
					}
				end
			end
		end
	end
	table.sort(specs, function(a, b)
		if a.weight ~= b.weight then return a.weight > b.weight end
		if #a.pieces ~= #b.pieces then return #a.pieces > #b.pieces end
		return a.key < b.key
	end)

	local seeds = {}
	for _, spec in ipairs(specs) do
		if #seeds >= max_seeds then break end
		local seed = copy_loadout(base)
		local ok = true
		for _, piece in ipairs(spec.pieces) do
			if not force_piece(seed, actor, piece) then ok = false break end
		end
		if ok then seeds[#seeds + 1] = seed end
	end
	return seeds
end

--- Choose the best carried loadout for `metric_id`.
-- `opts`:
--   log             function(message) for validation/internal messages
--   max_iterations  coordinate-ascent sweeps (default 8)
--   pair_candidates top mainhand/offhand candidates considered (default 6)
--   max_set_seeds   max complete-set seeds tried (default 4)
--
-- Returns `target, info` on success, or `nil, error`.
-- `target` includes active slots plus QS preservation and `weapon_set`.
function Loadout.select_target(actor, metric_id, opts)
	opts = opts or {}
	if not actor then return nil, "no actor" end
	local metric = Metric.get(metric_id)
	if not metric then return nil, "unknown metric: " .. tostring(metric_id) end
	if not metric.additive then return nil, "non-additive metrics are not implemented in v1" end

	local all_slots = Loadout.slots(actor)
	local active_slots, storage_slots = {}, {}
	for _, slot in ipairs(all_slots) do
		if slot.worn then
			active_slots[#active_slots + 1] = slot
		else
			storage_slots[#storage_slots + 1] = slot
		end
	end

	local worn_now = {}
	for _, slot in ipairs(active_slots) do
		if slot.object then worn_now[slot.object] = true end
	end

	local pool, pool_seen = {}, {}
	local function add_pool(o)
		if type(o) == "table" and not pool_seen[o] and not o.__transmo then
			pool_seen[o] = true
			pool[#pool + 1] = o
		end
	end
	for _, o in ipairs(Loadout.candidates(actor)) do add_pool(o) end
	-- Items already worn are candidates for their own (or a shared) slot.
	for _, slot in ipairs(active_slots) do add_pool(slot.object) end
	sort_pool(pool)

	local function score(loadout)
		local total = 0
		for _, slot in ipairs(active_slots) do
			local o = get_slot_on(slot, loadout)
			if o then total = total + Metric.contribution(actor, o, loadout, metric_id) end
		end
		return total
	end

	local candidates_by_slot = {}
	for _, slot in ipairs(active_slots) do
		local list = {}
		for _, o in ipairs(pool) do
			if Loadout.fits_slot(actor, o, slot.inven) then list[#list + 1] = o end
		end
		list[#list + 1] = false -- empty candidate
		candidates_by_slot[slot.inven_id] = candidates_by_slot[slot.inven_id] or {}
		candidates_by_slot[slot.inven_id][slot.index] = list
	end

	-- Best independent candidate per slot, then improve.
	local function greedy_seed()
		local loadout = {}
		for _, slot in ipairs(active_slots) do
			local best_object, best_score = false, score(loadout)
			for _, candidate in ipairs(candidates_by_slot[slot.inven_id][slot.index]) do
				if candidate and not used_elsewhere(loadout, candidate, slot.inven_id, slot.index) then
					set_slot_on(slot, loadout, candidate)
					local candidate_score = score(loadout)
					set_slot_on(slot, loadout, nil)
					if is_better(candidate, best_object, candidate_score, best_score, false, worn_now) then
						best_object, best_score = candidate, candidate_score
					end
				end
			end
			if best_object then set_slot_on(slot, loadout, best_object) end
		end
		return loadout
	end

	local main_slot, off_slot
	local ascent_slots = {}
	for _, slot in ipairs(active_slots) do
		if slot.inven.name == "MAINHAND" then
			main_slot = main_slot or slot
		elseif slot.inven.name == "OFFHAND" then
			off_slot = off_slot or slot
		else
			ascent_slots[#ascent_slots + 1] = slot
		end
	end

	local function optimize_pair(loadout)
		local current = {
			mh = main_slot and get_slot_on(main_slot, loadout) or nil,
			oh = off_slot and get_slot_on(off_slot, loadout) or nil,
		}
		local base = copy_loadout(loadout)
		if main_slot then set_slot_on(main_slot, base, nil) end
		if off_slot then set_slot_on(off_slot, base, nil) end

		local current_pair = { mh = current.mh, oh = current.oh }
		local current_legal = legal_pair(actor, main_slot, off_slot, current.mh, current.oh)
		local best_pair = current_legal and current_pair or { mh = nil, oh = nil }
		local best_score = current_legal and score(loadout) or score(base)

		local main_candidates = main_slot and rank_pair_candidates(actor, pool, main_slot.inven, metric_id, opts, current.mh) or { false }
		local off_candidates = off_slot and rank_pair_candidates(actor, pool, off_slot.inven, metric_id, opts, current.oh) or { false }
		if main_slot then
			local seen = {}
			for _, o in ipairs(main_candidates) do if o then seen[o] = true end end
			local explicit = {
				best_pair_candidate(actor, pool, main_slot.inven, metric_id,
					function(o) return o.slot_forbid == "OFFHAND" end),
				best_pair_candidate(actor, pool, main_slot.inven, metric_id,
					function(o) return o.slot_forbid ~= "OFFHAND" end),
			}
			for _, o in ipairs(explicit) do
				if o and not seen[o] then
					main_candidates[#main_candidates + 1] = o
					seen[o] = true
				end
			end
		end

		for _, mh in ipairs(main_candidates) do
			for _, oh in ipairs(off_candidates) do
				if legal_pair(actor, main_slot, off_slot, mh or nil, oh or nil) then
					local mh_obj, oh_obj = mh or nil, oh or nil
					local distinct = not (mh_obj and oh_obj and mh_obj == oh_obj)
					local blocked = (mh_obj and used_elsewhere(base, mh_obj, main_slot and main_slot.inven_id, main_slot and main_slot.index))
						or (oh_obj and off_slot and used_elsewhere(base, oh_obj, off_slot.inven_id, off_slot.index))
					if distinct and not blocked then
						local trial = copy_loadout(base)
						if main_slot then set_slot_on(main_slot, trial, mh_obj) end
						if off_slot then set_slot_on(off_slot, trial, oh_obj) end
						local candidate_score = score(trial)
						local candidate_pair = { mh = mh_obj, oh = oh_obj }
						if pair_is_better(candidate_pair, best_pair, candidate_score, best_score, current) then
							best_pair, best_score = candidate_pair, candidate_score
						end
					end
				end
			end
		end
		return best_pair, best_score
	end

	local function ascent(seed)
		local loadout = copy_loadout(seed)
		local current_score = score(loadout)
		local max_iterations = opts.max_iterations or 8

		for _ = 1, max_iterations do
			local improved = false

			for _, slot in ipairs(ascent_slots) do
				local current = get_slot_on(slot, loadout) or false
				local best_object, best_score = current, current_score
				for _, candidate in ipairs(candidates_by_slot[slot.inven_id][slot.index]) do
					if candidate ~= current and not used_elsewhere(loadout, candidate, slot.inven_id, slot.index) then
						set_slot_on(slot, loadout, candidate or nil)
						local candidate_score = score(loadout)
						set_slot_on(slot, loadout, current or nil)
						if is_better(candidate or false, best_object, candidate_score, best_score, current, worn_now) then
							best_object, best_score = candidate or false, candidate_score
						end
					end
				end
				if best_object ~= current then
					set_slot_on(slot, loadout, best_object or nil)
					current_score = best_score
					improved = true
				end
			end

			if main_slot or off_slot then
				local current_mh = main_slot and get_slot_on(main_slot, loadout) or nil
				local current_oh = off_slot and get_slot_on(off_slot, loadout) or nil
				local current_legal = legal_pair(actor, main_slot, off_slot, current_mh, current_oh)
				local pair, pair_score = optimize_pair(loadout)
				local pair_changed = pair.mh ~= current_mh or pair.oh ~= current_oh
				if pair_changed and (pair_score > current_score + EPSILON or not current_legal) then
					if main_slot then set_slot_on(main_slot, loadout, pair.mh) end
					if off_slot then set_slot_on(off_slot, loadout, pair.oh) end
					current_score = pair_score
					improved = true
				end
			end

			if not improved then break end
		end
		return loadout, current_score
	end

	local best_loadout, best_score = ascent(greedy_seed())

	-- Prefer the current loadout on equal score (less churn), but let it climb
	-- if it can still improve.
	local current_seed = {}
	for _, slot in ipairs(active_slots) do
		local o = get_slot(actor.inven, slot.inven_id, slot.index)
		if o then set_slot_on(slot, current_seed, o) end
	end
	local raw_current_score = score(current_seed)
	local current_loadout, current_score = ascent(current_seed)
	if current_score > best_score + EPSILON
		or (math.abs(current_score - best_score) <= EPSILON and raw_current_score >= best_score - EPSILON) then
		best_loadout, best_score = current_loadout, current_score
	end

	-- If a complete stat set is available, try it explicitly; ascent alone can
	-- be trapped by the temporarily worse individual set piece.
	local set_seeds = build_set_seeds(actor, pool, greedy_seed(), opts.max_set_seeds or 4)
	for _, seed in ipairs(set_seeds) do
		local loadout, candidate_score = ascent(seed)
		if candidate_score > best_score + EPSILON then
			best_loadout, best_score = loadout, candidate_score
		end
	end

	-- Build the full target: active slots from the winner, QS slots keep their
	-- current object unless that exact object was chosen for an active slot.
	local target = { weapon_set = actor.off_weapon_slots }
	local chosen = {}
	for _, slot in ipairs(active_slots) do
		local o = get_slot_on(slot, best_loadout)
		if o then
			set_slot_on(slot, target, o)
			chosen[o] = true
		end
	end
	for _, slot in ipairs(storage_slots) do
		if slot.object and not chosen[slot.object] then
			set_slot_on(slot, target, slot.object)
		end
	end

	if not Loadout.assert_unique(target, actor, opts) then
		return nil, "duplicate object in target"
	end

	return target, { score = best_score, metric = metric_id }
end

return Loadout
