-- Gearmaxxing -- swap engine: storage prep, ordered equip, force, validate,
-- rollback, and manual-equivalent energy cost.
--
-- P3 owner.  Revert (P4) reuses this engine with a snapshot as the target.
--
-- Public API:
--   Swap.swap(actor, target, opts) -> true | nil, error
--     opts.charge    bill energy on success (default true)
--     opts.strict    roll back instead of dropping an invalid target item
--     opts.log       function(message); defaults to game.logPlayer
--     opts.metric_id used to break the mainhand/offhand pair conflict tie
--
--   Swap.normalize_target(target) -> dense copy of a target map
--   Swap.plan_energy(actor, current, target) -> plan table
--
-- Target shape (see loadout.lua):
--   { [inven_id] = { [index] = object }, weapon_set = bool }
--
-- This module does not call doWear/doTakeoff: those force replacement
-- semantics, auto-switch tinkers, log per item, sort per item, and charge
-- energy at points we do not control.  Tinkers stay attached to their host
-- item and travel with it; doTakeoffTinker is never called.

local Loadout = require "mod.gearmaxxing.loadout"
local Metric = require "mod.gearmaxxing.metric"

local Swap = {}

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

local function attr(actor, name)
	if not actor or not actor.attr then return nil end
	return actor:attr(name)
end

local function set_attr(actor, name, value)
	if not actor or not actor.attr then return end
	actor:attr(name, value)
end

local function item_name(o)
	if type(o) ~= "table" then return "item" end
	if o.getName then
		local ok, name = pcall(o.getName, o, {no_count = true, do_color = true})
		if ok and name then return name end
	end
	return tostring(o.name or "item")
end

local function is_valid_index(index)
	return type(index) == "number" and index >= 1 and index == math.floor(index)
end

--- Copy a target/snapshot map into dense 1..n indexes per inventory.
-- Object order is preserved by ascending original index.  ToME inventories
-- are dense arrays, but P2 may leave gaps when assigning multiple items to
-- FINGER/GEM, so the swap engine always works on normalized maps.
function Swap.normalize_target(target)
	local out = {}
	if type(target) ~= "table" then return out end
	for inven_id, slots in pairs(target) do
		if type(inven_id) == "number" and type(slots) == "table" then
			local indexes = {}
			for index in pairs(slots) do
				if is_valid_index(index) and type(slots[index]) == "table" then
					indexes[#indexes + 1] = index
				end
			end
			table.sort(indexes)
			if #indexes > 0 then
				local dense = {}
				for i, index in ipairs(indexes) do dense[i] = slots[index] end
				out[inven_id] = dense
			end
		end
	end
	if target.weapon_set ~= nil then out.weapon_set = target.weapon_set end
	return out
end

local function active_invens(actor)
	local list = {}
	for inven_id, inven in pairs(actor and actor.inven or {}) do
		if type(inven_id) == "number" and inven and inven.worn then
			list[#list + 1] = { inven_id = inven_id, inven = inven }
		end
	end
	table.sort(list, function(a, b)
		return (a.inven.name or "") < (b.inven.name or "")
	end)
	return list
end

local function storage_invens(actor)
	local list = {}
	for inven_id, inven in pairs(actor and actor.inven or {}) do
		if type(inven_id) == "number" and inven and Loadout.is_storage_inven(inven) then
			list[#list + 1] = { inven_id = inven_id, inven = inven }
		end
	end
	table.sort(list, function(a, b)
		return (a.inven.name or "") < (b.inven.name or "")
	end)
	return list
end

local function slots_equal(a, b, max)
	local length = math.max(max or 0, #(a or {}), #(b or {}))
	for index = 1, length do
		local ao = a and a[index]
		local bo = b and b[index]
		if ao ~= bo then return false end
	end
	return true
end

--- Manual-equivalent energy plan for a swap.
-- Pure active <-> QS weapon-set swap: one quick switch, no per-pair takeoffs.
-- Mixed QS change: one quick switch, then takeoffs for active slots that still
-- differ after a hypothetical weapon-set switch.  Otherwise normal takeoffs.
-- `quick_wear_takeoff` (unless disabled) makes takeoffs free and sets
-- EFF_SWIFT_HANDS_CD once; `quick_weapon_swap` makes the quick switch free.
function Swap.plan_energy(actor, current, target)
	-- Accept raw target/snapshot maps (possibly with multi-index gaps).
	current = Swap.normalize_target(current or {})
	target = Swap.normalize_target(target or {})
	local plan = {
		qs_changed = false,
		quick_switch = false,
		takeoffs = 0,
		takeoff_energy = 0,
		energy = 0,
		quick_takeoff = false,
		swift_hands_cd = false,
	}

	local storages = storage_invens(actor)
	for _, entry in ipairs(storages) do
		if not slots_equal(current[entry.inven_id], target[entry.inven_id], entry.inven.max) then
			plan.qs_changed = true
			break
		end
	end

	local quick_weapon_swap = attr(actor, "quick_weapon_swap")
	plan.quick_switch = plan.qs_changed and not quick_weapon_swap

	local actives = active_invens(actor)

	-- Active-slot contents after the same weapon-set switch the player would
	-- have to perform to reach QS storage.  This is what the takeoff bill is
	-- measured against, so a pure swap does not charge per-pair takeoffs.
	local post = {}
	for _, entry in ipairs(actives) do
		post[entry.inven_id] = current[entry.inven_id]
	end
	if plan.qs_changed then
		for _, entry in ipairs(actives) do
			local name = entry.inven.name
			local qs_id = name and actor["INVEN_QS_" .. name]
			if qs_id and actor.inven[qs_id] then
				post[entry.inven_id] = current[qs_id]
			end
		end
	end

	for _, entry in ipairs(actives) do
		local inven_id = entry.inven_id
		local length = math.max(entry.inven.max or 0,
			#(post[inven_id] or {}), #(target[inven_id] or {}))
		for index = 1, length do
			local now = post[inven_id] and post[inven_id][index]
			local want = target[inven_id] and target[inven_id][index]
			if now ~= want and now ~= nil then
				plan.takeoffs = plan.takeoffs + 1
			end
		end
	end

	local quick = attr(actor, "quick_wear_takeoff")
	local disabled = attr(actor, "quick_wear_takeoff_disable")
	plan.quick_takeoff = (quick and not disabled) and true or false
	plan.takeoff_energy = plan.quick_takeoff and 0 or plan.takeoffs
	plan.energy = (plan.quick_switch and 1 or 0) + plan.takeoff_energy
	plan.swift_hands_cd = (quick and plan.takeoffs > 0) and true or false
	return plan
end

local function apply_weapon_set(actor, target)
	if target and target.weapon_set ~= nil and actor.off_weapon_slots ~= target.weapon_set then
		actor.off_weapon_slots = target.weapon_set
		actor.changed = true
	end
end

local function same_loadout(actor, current, target)
	local seen = {}
	for inven_id in pairs(current) do
		if type(inven_id) == "number" then seen[inven_id] = true end
	end
	for inven_id in pairs(target) do
		if type(inven_id) == "number" then seen[inven_id] = true end
	end
	for inven_id in pairs(seen) do
		local inven = actor.getInven and actor:getInven(inven_id)
		local max = inven and inven.max or nil
		if not slots_equal(current[inven_id], target[inven_id], max) then return false end
	end
	return true
end

-- Drop target inventories the actor does not have, and clamp multi-index
-- targets to the inventory's max.  These are target-shape problems, never a
-- reason to abort a strict Revert: report once and continue with what fits.
-- Strict aborts stay reserved for item placement/wear failures.
local function prune_target(actor, wanted, ctx)
	local notes = {}
	for inven_id, slots in pairs(wanted) do
		if type(inven_id) == "number" then
			local inven = actor.getInven and actor:getInven(inven_id)
			if not inven then
				wanted[inven_id] = nil
				notes[#notes + 1] = ("slot %s is unavailable"):format(tostring(inven_id))
			elseif not (inven.worn or Loadout.is_storage_inven(inven)) then
				wanted[inven_id] = nil
				notes[#notes + 1] = ("%s is not an equipment slot"):format(
					tostring(inven.name or inven_id))
			else
				local max = inven.max
				local count = #slots
				if max and count > max then
					notes[#notes + 1] = ("%s holds %d, not %d"):format(
						tostring(inven.name or inven_id), max, count)
					for index = count, max + 1, -1 do slots[index] = nil end
					if max == 0 then wanted[inven_id] = nil end
				end
			end
		end
	end
	if #notes > 0 then
		ctx.log(("Gearmaxxing: target entries ignored (%s); continuing."):format(
			table.concat(notes, "; ")))
	end
	return wanted
end

-- Number of carried model-slot objects that will have to live in the main
-- inventory at the peak of the swap (before equips pull target items out).
local function count_displaced(actor, current, target)
	local count = 0
	for inven_id, slots in pairs(current) do
		if type(inven_id) == "number" then
			local inven = actor.getInven and actor:getInven(inven_id)
			if inven and (inven.worn or Loadout.is_storage_inven(inven)) then
				local target_slots = target[inven_id]
				for index, o in pairs(slots) do
					if o and (not target_slots or target_slots[index] ~= o) then
						count = count + 1
					end
				end
			end
		end
	end
	return count
end

local function locate(actor, o)
	if not o then return nil end
	if actor.findInAllInventoriesByObject then
		local found, item, inven_id = actor:findInAllInventoriesByObject(o)
		if found then return inven_id, item end
	end
	for inven_id, inven in pairs(actor.inven or {}) do
		if type(inven_id) == "number" then
			for item, obj in ipairs(inven) do
				if obj == o then return inven_id, item end
			end
		end
	end
	return nil
end

local function add_to_main(actor, o)
	if not o then return true end
	return actor:addObject(actor.INVEN_INVEN, o, true) and true or false
end

-- Emergency restore when a displaced item cannot fit in the main inventory.
-- Re-adds it where it came from so it is never left in limbo; if that also
-- fails, drop it on the floor rather than losing the object entirely.
local function restore_to(actor, inven_id, index, o)
	if not o then return true end
	if inven_id and index and actor:addObject(inven_id, o, true, index) then
		return true
	end
	local g = get_game()
	local map = g and g.level and g.level.map
	if map and map.addObject and actor.x and actor.y then
		local ok, added = pcall(map.addObject, map, actor.x, actor.y, o)
		if ok and added ~= false then
			log_message(actor, nil, ("Gearmaxxing BUG: could not restore %s; dropped it on the floor."):format(
				item_name(o)))
			return true
		end
	end
	log_message(actor, nil, ("Gearmaxxing BUG: could not restore %s; item may be lost."):format(
		item_name(o)))
	return false
end

-- Remove an object from wherever it currently is, without charging energy.
-- Worn objects go through takeoffObject so on_cantakeoff is honoured.
local function detach(actor, o)
	local inven_id, item = locate(actor, o)
	if not inven_id then return nil, "item not found" end
	local inven = actor:getInven(inven_id)
	if inven and inven.worn then
		if Loadout.is_protected_item(o) then return nil, "protected item cannot be removed" end
		local removed = actor:takeoffObject(inven_id, item)
		if not removed then return nil, "cannot take off" end
		return removed
	end
	local removed = actor:removeObject(inven_id, item, true)
	if not removed then return nil, "cannot remove" end
	return removed
end

-- Free a target slot by taking off its current occupant (cleanup, no energy).
local function free_slot(actor, inven_id, index)
	local inven = actor:getInven(inven_id)
	local occupant = inven and inven[index]
	if not occupant then return true end
	if inven.worn and Loadout.is_protected_item(occupant) then
		return nil, "protected item cannot be removed"
	end
	local removed = actor:takeoffObject(inven_id, index)
	if not removed then return nil, "cannot take off slot occupant" end
	if not add_to_main(actor, removed) then
		restore_to(actor, inven_id, index, removed)
		return nil, "no room in inventory"
	end
	return true
end

-- wearObject does not remove the object from its current inventory, so detach
-- it first.  On refusal put it back in the main inventory, never in limbo.
local function try_wear(actor, want, inven_id, index)
	local inven = actor:getInven(inven_id)
	if not inven then return nil, "no such inventory" end
	if inven[index] == want then return true end
	local freed, ferr = free_slot(actor, inven_id, index)
	if not freed then return nil, ferr end
	local detached, derr = detach(actor, want)
	if not detached then return nil, derr end
	local ok = actor:wearObject(want, false, false, inven_id, index)
	if not ok then
		if not add_to_main(actor, want) then
			log_message(actor, nil, "Gearmaxxing BUG: could not return an unworn item to the inventory.")
		end
		return nil, "cannot wear"
	end
	return true
end

-- Add a target object into a worn slot without requirement checks.  Used for
-- PSIONIC_FOCUS (Telekinetic Grasp) and as the documented final force path.
local function force_place(actor, want, inven_id, index)
	local inven = actor:getInven(inven_id)
	if not inven then return nil, "no such inventory" end
	if inven[index] == want then return true end
	local freed, ferr = free_slot(actor, inven_id, index)
	if not freed then return nil, ferr end
	local detached, derr = detach(actor, want)
	if not detached then return nil, derr end
	local ok = actor:addObject(inven_id, want, nil, index)
	if not ok then
		if not add_to_main(actor, want) then
			log_message(actor, nil, "Gearmaxxing BUG: could not return an unplaced item to the inventory.")
		end
		return nil, "cannot place"
	end
	return true
end

local function target_active_slots(actor, target)
	local out = {}
	for _, entry in ipairs(active_invens(actor)) do
		local slots = target[entry.inven_id]
		if slots then
			for index = 1, #slots do
				local want = slots[index]
				if want then
					out[#out + 1] = {
						inven_id = entry.inven_id,
						inven = entry.inven,
						index = index,
						want = want,
					}
				end
			end
		end
	end
	local function rank(slot)
		local name = slot.inven.name
		if name == "MAINHAND" then return 2 end
		if name == "OFFHAND" then return 3 end
		if name == "PSIONIC_FOCUS" then return 4 end
		return 1 -- stat-providing armour/rings first, weapons last
	end
	table.sort(out, function(a, b)
		local ra, rb = rank(a), rank(b)
		if ra ~= rb then return ra < rb end
		local an, bn = a.inven.name or "", b.inven.name or ""
		if an ~= bn then return an < bn end
		return a.index < b.index
	end)
	return out
end

local function pair_conflict(actor, mh, oh)
	if not (mh and oh) then return false end
	local function forbidden(o, inven_id, other)
		if o.slot_forbid == other then
			if not actor.slotForbidCheck then return true end
			return actor:slotForbidCheck(o, inven_id) and true or false
		end
		return false
	end
	return forbidden(mh, actor.INVEN_MAINHAND, "OFFHAND")
		or forbidden(oh, actor.INVEN_OFFHAND, "MAINHAND")
end

local function score_item(actor, target, object, metric_id)
	if not metric_id or not Metric.get(metric_id) then return 0 end
	local ok, score = pcall(Metric.contribution, actor, object, target, metric_id)
	if ok and type(score) == "number" then return score end
	return 0
end

local function drop_worn_slot(actor, inven_id, index)
	local inven = actor:getInven(inven_id)
	local current = inven and inven[index]
	if current and Loadout.is_protected_item(current) then
		return nil, "protected item cannot be removed"
	end
	local removed = actor:takeoffObject(inven_id, index)
	if not removed then return nil, "cannot take off" end
	if not add_to_main(actor, removed) then
		restore_to(actor, inven_id, index, removed)
		return nil, "no room in inventory"
	end
	return removed
end

local function do_swap(actor, current, target, ctx)
	local log = ctx.log

	-- 1. Storage preparation.  QS_* slots are not worn: removeObject/addObject
	-- do not call onWear/onTakeoff and no per-item energy is charged here.
	for _, entry in ipairs(storage_invens(actor)) do
		local inven = entry.inven
		local slots = target[entry.inven_id]
		for index = #inven, 1, -1 do
			local o = inven[index]
			local want = slots and slots[index]
			if o and o ~= want then
				local removed = actor:removeObject(entry.inven_id, index, true)
				if not removed then
					log(("Gearmaxxing: cannot remove %s from storage."):format(item_name(o)))
					return nil, "cannot remove stored item"
				end
				if not add_to_main(actor, removed) then
					restore_to(actor, entry.inven_id, index, removed)
					log("Gearmaxxing: not enough room in your inventory; equipment unchanged.")
					return nil, "no inventory room"
				end
			end
		end
	end

	-- 2. Unequip active slots that do not already hold their target object.
	-- takeoffObject honours on_cantakeoff; a refusal aborts and rolls back.
	for _, entry in ipairs(active_invens(actor)) do
		local inven = entry.inven
		local slots = target[entry.inven_id]
		for index = #inven, 1, -1 do
			local o = inven[index]
			local want = slots and slots[index]
			if o and o ~= want then
				if Loadout.is_protected_item(o) then
					log(("Gearmaxxing: %s cannot be removed; equipment unchanged."):format(item_name(o)))
					return nil, "protected item"
				end
				local removed = actor:takeoffObject(entry.inven_id, index)
				if not removed then
					log(("Gearmaxxing: cannot take off %s; equipment unchanged."):format(item_name(o)))
					return nil, "takeoff refused"
				end
				if not add_to_main(actor, removed) then
					restore_to(actor, entry.inven_id, index, removed)
					log("Gearmaxxing: not enough room in your inventory; equipment unchanged.")
					return nil, "no inventory room"
				end
			end
		end
	end

	-- 3. Equip fixpoint.  Earlier items usually unlock later requirements.
	local slots = target_active_slots(actor, target)
	for _ = 1, #slots * 2 + 1 do
		local progress = false
		for _, slot in ipairs(slots) do
			local inven = slot.inven
			if inven.name ~= "PSIONIC_FOCUS" and inven[slot.index] ~= slot.want then
				local ok = try_wear(actor, slot.want, slot.inven_id, slot.index)
				if ok then progress = true end
			end
		end
		if not progress then break end
	end

	-- 4. Still-stuck items: retry, honour canWearObject/on_canwear, and never
	-- force-place an item those gates reject.  PSIONIC_FOCUS always uses
	-- addObject (Telekinetic Grasp), accepting weapons or gems only.
	for _, slot in ipairs(slots) do
		local inven, want = slot.inven, slot.want
		if inven[slot.index] ~= want then
			if inven.name == "PSIONIC_FOCUS" then
				if Loadout.fits_slot(actor, want, inven) then
					local ok, err = force_place(actor, want, slot.inven_id, slot.index)
					if not ok then
						log(("Gearmaxxing: could not place %s in your psionic focus (%s)."):format(
							item_name(want), tostring(err)))
						if ctx.strict then return nil, "cannot place psionic focus item" end
					end
				else
					log(("Gearmaxxing: %s cannot be placed in your psionic focus (weapon or gem only)."):format(
						item_name(want)))
				end
			else
				local can, reason = true, nil
				if actor.canWearObject then
					local called, ok, err = pcall(actor.canWearObject, actor, want, inven.name)
					if not called then
						can, reason = false, "error: " .. tostring(ok)
					else
						can, reason = ok and true or false, err
					end
				end
				if not can then
					log(("Gearmaxxing: %s cannot be equipped (%s); left in your inventory."):format(
						item_name(want), tostring(reason or "cannot wear")))
				else
					local equipped, err = try_wear(actor, want, slot.inven_id, slot.index)
					if not equipped then
						local refused = want.check and want:check("on_canwear", actor, inven)
						if refused then
							log(("Gearmaxxing: %s refuses to be worn; left in your inventory."):format(
								item_name(want)))
						else
							log(("Gearmaxxing: could not equip %s (%s)."):format(
								item_name(want), tostring(err)))
							if ctx.strict then return nil, "cannot equip target item" end
						end
					end
				end
			end
		end
	end

	local target_objects = {}
	for inven_id, target_slots in pairs(target) do
		if type(inven_id) == "number" then
			local set = {}
			for _, o in pairs(target_slots) do set[o] = true end
			target_objects[inven_id] = set
		end
	end

	-- Target shape is authoritative: a worn slot with no target entry ends
	-- empty.  Step 2 normally handles this; this pass also catches index
	-- shifts and items some onWear side effect may have left behind.
	for _, entry in ipairs(active_invens(actor)) do
		local inven = entry.inven
		local wanted = target_objects[entry.inven_id] or {}
		for index = #inven, 1, -1 do
			local o = inven[index]
			if o and not wanted[o] then
				local removed, err = drop_worn_slot(actor, entry.inven_id, index)
				if not removed then
					log(("Gearmaxxing: cannot remove %s (%s)."):format(
						item_name(o), tostring(err)))
					return nil, "cannot clear target slot"
				end
			end
		end
	end

	-- 5. Final validation of the actual worn end state.  A forced target item
	-- may be legal now; if not, drop it rather than leave an illegal set.
	local mh_inven = actor.INVEN_MAINHAND and actor:getInven(actor.INVEN_MAINHAND)
	local oh_inven = actor.INVEN_OFFHAND and actor:getInven(actor.INVEN_OFFHAND)
	local mh = mh_inven and mh_inven[1]
	local oh = oh_inven and oh_inven[1]
	if mh and oh and pair_conflict(actor, mh, oh) then
		-- Strict mode (Revert) must not silently drop half of the snapshot:
		-- abort before touching either item and let the caller roll back.
		if ctx.strict then
			log(("Gearmaxxing: %s and %s cannot be used together in this loadout."):format(
				item_name(mh), item_name(oh)))
			return nil, "pair conflict"
		end
		local mh_score = score_item(actor, target, mh, ctx.metric_id)
		local oh_score = score_item(actor, target, oh, ctx.metric_id)
		local keep, drop, drop_id, drop_index
		if oh_score > mh_score + EPSILON then
			keep, drop, drop_id, drop_index = oh, mh, actor.INVEN_MAINHAND, 1
		else
			keep, drop, drop_id, drop_index = mh, oh, actor.INVEN_OFFHAND, 1
		end
		log(("Gearmaxxing: %s and %s cannot be used together; keeping %s, moving %s to your inventory."):format(
			item_name(mh), item_name(oh), item_name(keep), item_name(drop)))
		local removed, err = drop_worn_slot(actor, drop_id, drop_index)
		if not removed then
			log(("Gearmaxxing: %s; equipment unchanged."):format(tostring(err)))
			return nil, "pair conflict could not be resolved"
		end
	end

	local dropped = {}
	for _, entry in ipairs(active_invens(actor)) do
		local inven = entry.inven
		if inven.name ~= "PSIONIC_FOCUS" then
			local wanted = target_objects[entry.inven_id] or {}
			for index = #inven, 1, -1 do
				local o = inven[index]
				if o and wanted[o] and not Loadout.is_protected_item(o) then
					local ok, reason = true, nil
					if actor.canWearObject then
						local called, res, rsn = pcall(actor.canWearObject, actor, o, inven.name)
						if not called then
							ok, reason = false, "error: " .. tostring(res)
						else
							ok, reason = res and true or false, rsn
						end
					end
					local refused = false
					if ok and o.check then
						local called, res = pcall(o.check, o, "on_canwear", actor, inven)
						refused = (not called) or (res and true or false)
					end
					if not ok or refused then
						local why = (not ok) and tostring(reason or "cannot wear") or "on_canwear refused"
						local removed, err = drop_worn_slot(actor, entry.inven_id, index)
						if not removed then
							log(("Gearmaxxing: cannot remove invalid item %s (%s)."):format(
								item_name(o), tostring(err)))
							return nil, "invalid item could not be removed"
						end
						dropped[#dropped + 1] = ("%s (%s)"):format(item_name(o), why)
					end
				end
			end
		end
	end
	if #dropped > 0 then
		log(("Gearmaxxing: %s could not be equipped; left in your inventory."):format(
			table.concat(dropped, ", ")))
	end

	-- 6. Storage fill.  No requirement check, no onWear (QS slots are not worn).
	for _, entry in ipairs(storage_invens(actor)) do
		local inven = entry.inven
		local target_slots = target[entry.inven_id]
		if target_slots then
			for index = 1, #target_slots do
				local want = target_slots[index]
				if want and inven[index] ~= want then
					local occupant = inven[index]
					if occupant and occupant ~= want then
						local removed = actor:removeObject(entry.inven_id, index, true)
						if not removed or not add_to_main(actor, removed) then
							if removed then restore_to(actor, entry.inven_id, index, removed) end
							log("Gearmaxxing: not enough room in your inventory; equipment unchanged.")
							return nil, "no inventory room"
						end
					end
					local detached, derr = detach(actor, want)
					if not detached then
						log(("Gearmaxxing: cannot move %s to storage (%s)."):format(
							item_name(want), tostring(derr)))
						if ctx.strict then return nil, "cannot store target item" end
					else
						local ok = actor:addObject(entry.inven_id, want, nil, index)
						if not ok then
							add_to_main(actor, want)
							log(("Gearmaxxing: cannot store %s; left in your inventory."):format(
								item_name(want)))
							if ctx.strict then return nil, "cannot store target item" end
						end
					end
				end
			end
		end
	end

	-- QS ends exactly as specified: anything not named by the target is storage
	-- overflow and goes to the main inventory (no energy; storage is not worn).
	for _, entry in ipairs(storage_invens(actor)) do
		local inven = entry.inven
		local wanted = target_objects[entry.inven_id] or {}
		for index = #inven, 1, -1 do
			local o = inven[index]
			if o and not wanted[o] then
				local removed = actor:removeObject(entry.inven_id, index, true)
				if not removed or not add_to_main(actor, removed) then
					if removed then restore_to(actor, entry.inven_id, index, removed) end
					log("Gearmaxxing: not enough room in your inventory; equipment unchanged.")
					return nil, "no inventory room"
				end
			end
		end
	end

	-- 7. Fixups once.  onWear/onTakeoff already ran per item; this settles the
	-- final set (sustains, reload/step-up/lightning, two-handed penalty, order).
	if actor.actorCheckSustains then actor:actorCheckSustains(true) end
	if actor.breakReloading then actor:breakReloading() end
	if actor.breakStepUp then actor:breakStepUp() end
	if actor.breakLightningSpeed then actor:breakLightningSpeed() end
	if actor.checkTwoHandedPenalty then actor:checkTwoHandedPenalty() end
	if actor.sortInven then actor:sortInven() end
	actor.changed = true

	return true
end

local function apply_energy(actor, plan)
	if not plan then return end
	if plan.quick_switch and actor.useEnergy then
		actor:useEnergy()
	end
	if not plan.quick_takeoff and actor.useEnergy then
		for _ = 1, plan.takeoffs do actor:useEnergy() end
	end
	if plan.swift_hands_cd and actor.setEffect and actor.EFF_SWIFT_HANDS_CD then
		actor:setEffect(actor.EFF_SWIFT_HANDS_CD, 1, {})
		if actor.tmp and actor.tmp[actor.EFF_SWIFT_HANDS_CD] then
			actor.tmp[actor.EFF_SWIFT_HANDS_CD].dur = 0
		end
	end
end

local function describe_loadout(actor)
	local parts = {}
	local ok, snapshot = pcall(Loadout.snapshot, actor)
	if not ok or type(snapshot) ~= "table" then return "<unavailable>" end
	for _, entry in ipairs(active_invens(actor)) do
		for index, o in ipairs(entry.inven) do
			parts[#parts + 1] = ("%s[%d]=%s"):format(
				tostring(entry.inven.name), index, item_name(o))
		end
	end
	for _, entry in ipairs(storage_invens(actor)) do
		for index, o in ipairs(entry.inven) do
			parts[#parts + 1] = ("%s[%d]=%s"):format(
				tostring(entry.inven.name), index, item_name(o))
		end
	end
	return table.concat(parts, ", ")
end

--- Perform a loadout swap.
-- Returns `true` on success, or `nil, error`.  On any abort the original
-- loadout is restored with a free (charge=false) rollback.
function Swap.swap(actor, target, opts)
	opts = opts or {}
	local log = function(msg) log_message(actor, opts, msg) end
	local ctx = {
		log = log,
		strict = opts.strict and true or false,
		metric_id = opts.metric_id,
	}

	if not actor then return nil, "no actor" end
	if actor.dead then
		log("You cannot change your equipment while dead!")
		return nil, "dead"
	end
	if actor.no_inventory_access or attr(actor, "no_inventory_access") then
		log("You cannot access your inventory!")
		return nil, "no_inventory_access"
	end
	if attr(actor, "sleep") and not attr(actor, "lucid_dreamer") then
		log("You cannot change your equipment while sleeping!")
		return nil, "sleep"
	end
	if attr(actor, "no_equipment_changes") then
		log("You cannot change your equipment!")
		return nil, "no_equipment_changes"
	end
	if type(target) ~= "table" then return nil, "no target" end
	if not actor.getInven or not actor.inven then return nil, "actor has no inventory" end

	local current = Swap.normalize_target(Loadout.snapshot(actor))
	local wanted = Swap.normalize_target(target)

	Loadout.validate(wanted, actor, { log = log })
	local pruned, perr = prune_target(actor, wanted, ctx)
	if not pruned then return nil, perr end
	if not Loadout.assert_unique(wanted, actor, { log = log }) then
		return nil, "duplicate object in target"
	end

	if same_loadout(actor, current, wanted) then
		apply_weapon_set(actor, wanted)
		return true
	end

	-- Worn Bikini/Mankini must never be taken off by Gearmaxxing.
	for inven_id, slots in pairs(actor.inven or {}) do
		if type(inven_id) == "number" and slots and slots.worn then
			for index, o in ipairs(slots) do
				if o and Loadout.is_protected_item(o) then
					local want_slots = wanted[inven_id]
					if not (want_slots and want_slots[index] == o) then
						log(("Gearmaxxing: %s cannot be removed; equipment unchanged."):format(
							item_name(o)))
						return nil, "protected item"
					end
				end
			end
		end
	end

	-- Cheap capacity guard before touching anything.  At the peak of the
	-- swap every displaced model-slot object sits in the main inventory.
	-- Rollback must always attempt to restore, even if the forward pass left
	-- the pack unusually full; per-call addObject failures still abort safely.
	local displaced = opts._rollback and 0 or count_displaced(actor, current, wanted)
	local main = actor:getInven(actor.INVEN_INVEN)
	if displaced > 0 and main then
		local max = main.max
		if (actor.canAddToInven and not actor:canAddToInven(actor.INVEN_INVEN))
			or (max and #main + displaced > max) then
			log("Gearmaxxing: not enough room in your inventory; equipment unchanged.")
			return nil, "inventory_full"
		end
	end

	local plan = Swap.plan_energy(actor, current, wanted)
	local had_no_sound = attr(actor, "no_sound")
	if not had_no_sound then set_attr(actor, "no_sound", 1) end

	local success, res, err = pcall(do_swap, actor, current, wanted, ctx)
	if not success then
		err = "internal error: " .. tostring(res)
		res = nil
	end

	if not res and not opts._rollback then
		log(("Gearmaxxing: swap aborted (%s); restoring your previous loadout."):format(
			tostring(err)))
		local rok, rerr = Swap.swap(actor, current, {
			charge = false,
			strict = false,
			log = opts.log,
			metric_id = opts.metric_id,
			_rollback = true,
		})
		if not rok then
			log(("Gearmaxxing BUG: rollback failed (%s). Current loadout: %s"):format(
				tostring(rerr), describe_loadout(actor)))
		end
	elseif not res and opts._rollback then
		log(("Gearmaxxing BUG: rollback swap failed (%s). Current loadout: %s"):format(
			tostring(err), describe_loadout(actor)))
	end

	if not had_no_sound then set_attr(actor, "no_sound", -1) end

	if not res then return nil, err or "swap failed" end

	apply_weapon_set(actor, wanted)
	if opts.charge ~= false then
		apply_energy(actor, plan)
	end
	return true
end

return Swap
