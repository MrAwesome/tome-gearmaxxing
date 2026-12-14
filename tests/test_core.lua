-- Headless regression tests for Gearmaxxing core (Snapshot/Maximize/Revert).
-- Run from anywhere with: lua5.1 tests/test_core.lua

local script = arg[0] or "tests/test_core.lua"
local root = script:match("^(.*)/[^/]+$") or "."
package.path = root .. "/../overload/?.lua;" .. package.path

-- ToME's game registry only tracks entities that canAct(). Ordinary objects
-- cannot, so game:hasEntity(o) is nil for carried items. Emulate that here:
-- this is the exact condition that used to make Loadout.validate drop all items.
_G.game = {
	entities = {},
	hasEntity = function(self, e) return self.entities[e.uid] end,
	addEntity = function(self, e) self.entities[e.uid] = e end,
	log = function() end,
	logPlayer = function(_, _, msg) print("GAME LOG: " .. msg) end,
}

local Actions = require "mod.gearmaxxing.actions"

local INVEN = 1
local MAINHAND, OFFHAND, BODY, HEAD, RING, INVEN_INVEN = 2, 3, 4, 5, 6, 7
local QS_MAINHAND = 8

local function item(name, slot, str, extra)
	return {
		name = name,
		slot = slot,
		type = extra and extra.type or "armor",
		subtype = extra and extra.subtype,
		material_level = 1,
		wielder = { inc_stats = { [1] = str or 0 } },
		stackable = function() return false end,
		getNumber = function() return 1 end,
		check = function() return false end,
		getName = function(self) return self.name end,
		wornInven = function(self) return self.slot end,
	}
end

local Actor = {}
Actor.__index = Actor

function Actor.new()
	local a = setmetatable({}, Actor)
	a.INVEN_INVEN = INVEN_INVEN
	a.INVEN_MAINHAND = MAINHAND
	a.INVEN_OFFHAND = OFFHAND
	a.INVEN_BODY = BODY
	a.INVEN_HEAD = HEAD
	a.INVEN_FINGER = RING
	a.INVEN_QS_MAINHAND = QS_MAINHAND
	a.inven_def = {}
	a.inven = {
		[INVEN_INVEN] = { name = "INVEN", worn = false, max = 50, stack_limit = 100 },
		[MAINHAND] = { name = "MAINHAND", worn = true, max = 1 },
		[OFFHAND] = { name = "OFFHAND", worn = true, max = 1 },
		[BODY] = { name = "BODY", worn = true, max = 1 },
		[HEAD] = { name = "HEAD", worn = true, max = 1 },
		[RING] = { name = "FINGER", worn = true, max = 2 },
		[QS_MAINHAND] = { name = "QS_MAINHAND", worn = false, max = 1 },
	}
	for id, inv in pairs(a.inven) do
		inv.id = id
		a.inven_def[id] = {
			short_name = inv.name,
			name = inv.name,
			is_worn = inv.worn,
			stack_limit = inv.stack_limit,
		}
	end
	a.stats = { 10, 10, 10, 10, 10, 10, 10 }
	a.inc_stats = {}
	a.compute_vals = { n = 0 }
	a.off_weapon_slots = false
	return a
end

function Actor:getInven(id)
	if type(id) == "number" then return self.inven[id] end
	if type(id) == "string" then return self.inven[self["INVEN_" .. id]] end
	return id
end
function Actor:getStat(id) return (self.stats[id] or 10) + (self.inc_stats[id] or 0) end
function Actor:attr() return nil end
function Actor:addTemporaryValue() return 0 end
function Actor:removeTemporaryValue() end
function Actor:getObjectOffslot(o) return o.offslot end
function Actor:slotForbidCheck() return true end
function Actor:canWearObject(o, try_slot)
	if try_slot and try_slot ~= o.slot and try_slot ~= o.offslot then
		return nil, "wrong equipment slot"
	end
	return true
end
function Actor:findInAllInventoriesByObject(o)
	for id, inv in pairs(self.inven) do
		for i, obj in ipairs(inv) do
			if obj == o then return o, i, id end
		end
	end
end
function Actor:searchAllInventories(o)
	for id, inv in pairs(self.inven) do
		for i, obj in ipairs(inv) do
			if obj == o then return o, i end
		end
	end
end
function Actor:canAddToInven(id)
	local inv = self:getInven(id)
	return #inv < inv.max
end
function Actor:addObject(inven_id, o, no_unstack, force_item)
	local inv = self:getInven(inven_id)
	if #inv >= inv.max then return false end
	force_item = math.min(#inv + 1, force_item or #inv + 1)
	table.insert(inv, force_item, o)
	return true
end
function Actor:removeObject(inven_id, item_index)
	local inv = self:getInven(inven_id)
	if not inv[item_index] then return nil end
	return table.remove(inv, item_index)
end
function Actor:takeoffObject(inven_id, item_index)
	local inv = self:getInven(inven_id)
	if not inv or not inv[item_index] then return false end
	return table.remove(inv, item_index)
end
function Actor:wearObject(o, replace, vocal, force_inven, force_item)
	local inv = self:getInven(force_inven)
	if #inv >= inv.max then return false end
	table.insert(inv, math.min(#inv + 1, force_item or #inv + 1), o)
	return true
end
function Actor:wornName(slot_id)
	local inv = self.inven[slot_id]
	return inv[1] and inv[1].name or nil
end

local function build_actor()
	local a = Actor.new()
	a.inven[MAINHAND][1] = item("sword", "MAINHAND", 15, { type = "weapon" })
	a.inven[OFFHAND][1] = item("shield", "OFFHAND", 5, { type = "armor" })
	a.inven[BODY][1] = item("body", "BODY", 20)
	a.inven[HEAD][1] = item("helm", "HEAD", 10)
	a.inven[RING][1] = item("ring1", "FINGER", 8)
	a.inven[INVEN_INVEN][1] = item("spare", "HEAD", 30)
	a.inven[QS_MAINHAND][1] = item("qs_sword", "MAINHAND", 5, { type = "weapon" })
	return a
end

local function assert_eq(actual, expected, label)
	if actual ~= expected then
		error(("%s: expected %s, got %s"):format(tostring(label), tostring(expected), tostring(actual)), 2)
	end
end

-- 1) Snapshot -> Maximize -> Revert with ordinary objects (hasEntity == nil).
do
	local a = build_actor()
	local logs = {}
	local opts = { log = function(msg) logs[#logs + 1] = msg end }

	assert(Actions.snapshot(a, opts), "snapshot succeeds")
	assert(Actions.maximize(a, "stat:str", opts), "maximize succeeds")

	assert_eq(a:wornName(HEAD), "spare", "maximize equips best head item")
	assert_eq(a:wornName(MAINHAND), "sword", "maximize keeps mainhand")
	assert_eq(a.inven[INVEN_INVEN][1] and a.inven[INVEN_INVEN][1].name, "helm",
		"displaced helm moved into main inventory")
	for _, line in ipairs(logs) do
		assert(not line:find("dropped", 1, true), "maximize must not drop valid items: " .. line)
	end
	assert(logs[#logs]:find("gear bonus 78", 1, true), "maximize reports applied gear bonus")

	logs = {}
	assert(Actions.revert(a, opts), "revert succeeds")
	assert_eq(a:wornName(HEAD), "helm", "revert restores head slot")
	assert_eq(a:wornName(MAINHAND), "sword", "revert restores mainhand")
	assert_eq(a.inven[INVEN_INVEN][1] and a.inven[INVEN_INVEN][1].name, "spare",
		"revert returns spare to main inventory")
	assert_eq(a.inven[QS_MAINHAND][1] and a.inven[QS_MAINHAND][1].name, "qs_sword",
		"revert restores QS slot")
	for _, line in ipairs(logs) do
		assert(not line:find("dropped", 1, true), "revert must not drop valid items: " .. line)
	end
end

-- 2) Missing snapshot item is dropped, remaining items still restored.
do
	local a = build_actor()
	local logs = {}
	local opts = { log = function(msg) logs[#logs + 1] = msg end }

	assert(Actions.snapshot(a, opts), "snapshot succeeds")
	-- Simulate head item being sold/destroyed before revert.
	a.inven[HEAD][1] = nil
	logs = {}
	assert(Actions.revert(a, opts), "revert continues when an item is missing")
	assert_eq(a:wornName(HEAD), nil, "missing item is not restored")
	assert_eq(a:wornName(MAINHAND), "sword", "other items still restored")
	local saw_drop = false
	for _, line in ipairs(logs) do
		if line:find("dropped", 1, true) then saw_drop = true end
	end
	assert(saw_drop, "missing item drop is logged")
end

-- 3) Saved loadouts: save, apply, rename, delete, and snapshot isolation.
do
	local a = build_actor()
	local logs = {}
	local opts = { log = function(msg) logs[#logs + 1] = msg end }

	assert(Actions.snapshot(a, opts), "snapshot succeeds")
	assert(Actions.maximize(a, "stat:str", opts), "maximize succeeds")
	assert_eq(a:wornName(HEAD), "spare", "maximized head equipped")

	local saved, info = Actions.save_loadout(a, "  max strength  ", opts)
	assert(saved, "save loadout succeeds")
	assert_eq(info.name, "max strength", "loadout name is trimmed")
	assert_eq(info.count, 6, "saved loadout stores worn + QS items")

	-- Revert returns to helm, then applying the saved loadout returns to spare.
	assert(Actions.revert(a, opts), "revert to snapshot succeeds")
	assert_eq(a:wornName(HEAD), "helm", "snapshot revert restores helm")
	assert(Actions.apply_loadout(a, "max strength", opts), "apply saved loadout succeeds")
	assert_eq(a:wornName(HEAD), "spare", "applied loadout equips spare")

	-- Applying a saved loadout must not overwrite the temporary snapshot.
	assert(Actions.revert(a, opts), "revert after apply succeeds")
	assert_eq(a:wornName(HEAD), "helm", "temporary snapshot still intact after apply")

	local list = Actions.loadouts(a)
	assert_eq(#list, 1, "one saved loadout listed")
	assert_eq(list[1].name, "max strength", "listed loadout name")
	assert_eq(list[1].count, 6, "listed loadout item count")

	assert(Actions.rename_loadout(a, "max strength", "max str", opts), "rename succeeds")
	list = Actions.loadouts(a)
	assert_eq(list[1].name, "max str", "renamed loadout listed")
	assert(not Actions.rename_loadout(a, "max str", "  ", opts), "empty rename rejected")
	assert(Actions.save_loadout(a, "other", opts), "second loadout saved")
	assert(not Actions.rename_loadout(a, "other", "max str", opts), "rename collision rejected")
	assert(Actions.delete_loadout(a, "max str", opts), "delete succeeds")
	list = Actions.loadouts(a)
	assert_eq(#list, 1, "deleted loadout removed")
	assert_eq(list[1].name, "other", "remaining loadout kept")
	assert(not Actions.apply_loadout(a, "max str", opts), "applying deleted loadout fails")
end

-- 4) Saved loadout with a missing item drops it and still applies the rest.
do
	local a = build_actor()
	local logs = {}
	local opts = { log = function(msg) logs[#logs + 1] = msg end }

	assert(Actions.save_loadout(a, "base", opts), "save loadout succeeds")
	-- Change current gear, then remove the saved helm item before applying.
	assert(Actions.snapshot(a, opts), "snapshot succeeds")
	assert(Actions.maximize(a, "stat:str", opts), "maximize succeeds")
	a.inven[INVEN_INVEN][1] = nil -- helm displaced to main inventory is sold
	logs = {}
	assert(Actions.apply_loadout(a, "base", opts), "apply continues with missing item")
	assert_eq(a:wornName(HEAD), nil, "missing saved helm not restored")
	assert_eq(a:wornName(MAINHAND), "sword", "other saved items restored")
	local saw_drop = false
	for _, line in ipairs(logs) do
		if line:find("dropped", 1, true) then saw_drop = true end
	end
	assert(saw_drop, "missing saved item drop is logged")
end

-- 5) Empty saved loadout clears worn/QS slots on apply.
do
	local a = Actor.new()
	local opts = { log = function() return end }
	assert(Actions.save_loadout(a, "empty", opts), "save empty loadout succeeds")
	a.inven[MAINHAND][1] = item("sword", "MAINHAND", 15, { type = "weapon" })
	a.inven[OFFHAND][1] = item("shield", "OFFHAND", 5, { type = "armor" })
	a.inven[BODY][1] = item("body", "BODY", 20)
	a.inven[HEAD][1] = item("helm", "HEAD", 10)
	a.inven[QS_MAINHAND][1] = item("qs_sword", "MAINHAND", 5, { type = "weapon" })

	assert(Actions.apply_loadout(a, "empty", opts), "apply empty loadout succeeds")
	for id, inv in pairs(a.inven) do
		if inv.worn or tostring(inv.name):sub(1, 3) == "QS_" then
			assert_eq(#inv, 0, "empty loadout clears " .. tostring(inv.name))
		end
	end
	assert_eq(#a.inven[INVEN_INVEN], 5, "all displaced items stay in main inventory")
end

-- 6) Name validation.
do
	assert(Actions.normalize_loadout_name("  abc  ") == "abc", "trims names")
	assert(Actions.normalize_loadout_name("") == nil, "rejects empty names")
	assert(Actions.normalize_loadout_name("   ") == nil, "rejects whitespace-only names")
	assert(Actions.normalize_loadout_name(string.rep("x", 41)) == nil, "rejects overlong names")
	assert(Actions.normalize_loadout_name("bad\nname") == nil, "rejects control characters")
end

print("test_core: all checks passed")
