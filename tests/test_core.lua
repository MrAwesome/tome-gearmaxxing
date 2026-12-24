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
	game = nil,
	log = function() end,
	logPlayer = function(a, b, c)
		local msg = c or b
		print("GAME LOG: " .. tostring(msg))
	end,
}

local Actions = require "mod.gearmaxxing.actions"
local Loadout = require "mod.gearmaxxing.loadout"
local Swap = require "mod.gearmaxxing.swap"

local INVEN = 1
local MAINHAND, OFFHAND, BODY, HEAD, RING, INVEN_INVEN = 2, 3, 4, 5, 6, 7
local QS_MAINHAND = 8

local function item(name, slot, str, extra)
	extra = extra or {}
	local inc_stats = extra.inc_stats or { [1] = str or 0 }
	local wielder = { inc_stats = inc_stats }
	if extra.wielder then
		for k, v in pairs(extra.wielder) do wielder[k] = v end
	end
	local o = {
		name = name,
		slot = slot,
		type = extra.type or "armor",
		subtype = extra.subtype,
		material_level = 1,
		wielder = wielder,
		stackable = function() return false end,
		getNumber = function() return 1 end,
		check = function(self, prop, ...)
			if type(self[prop]) == "function" then return self[prop](self, ...) end
			return false
		end,
		getName = function(self) return self.name end,
		wornInven = function(self) return self.slot end,
	}
	for k, v in pairs(extra) do
		if k ~= "inc_stats" and k ~= "wielder" then o[k] = v end
	end
	return o
end

local function deep_copy(t)
	if type(t) ~= "table" then return t end
	local copy = {}
	for k, v in pairs(t) do copy[k] = deep_copy(v) end
	return copy
end

local TALENT_IDS = { "T_STONESHIELD", "T_SKIRMISHER_BUCKLER_EXPERTISE", "T_AGILE_DEFENSE",
	"T_STRENGTH_OF_PURPOSE", "T_STATIC_SHOCK", "T_OVERRUN", "T_MECHARACHNID_LINK",
	"T_SHOOT", "T_STEAM_POOL", "T_CREATE_TINKER", "T_BLOCK" }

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
	for _, id in ipairs(TALENT_IDS) do a[id] = id end
	a.talents = {}
	a.attrs = {}
	a.item_talent_levels_learnt = {}
	a.level = 50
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
local STAT_STRING_IDS = { str = 1, dex = 2, mag = 3, wil = 4, cun = 5, con = 6, lck = 7 }
function Actor:getStat(id)
	if type(id) == "string" then id = STAT_STRING_IDS[id:lower()] or id end
	local total = (self.stats[id] or 10) + (self.inc_stats[id] or 0)
	for _, inv in pairs(self.inven) do
		if inv.worn then
			for _, o in ipairs(inv) do
				local inc = o.wielder and o.wielder.inc_stats
				if inc then
					total = total + (inc[id] or 0)
					for stat_name, stat_id in pairs(STAT_STRING_IDS) do
						if stat_id == id then total = total + (inc[stat_name] or 0) end
					end
				end
			end
		end
	end
	return total
end
function Actor:attr(name, value, fix)
	if value then
		self.attrs[name] = fix and value or ((self.attrs[name] or 0) + value)
		return nil
	end
	local v = self.attrs[name]
	if v and v ~= 0 and v ~= false then return v end
	return nil
end
function Actor:check(prop, ...)
	local handler = self[prop]
	if type(handler) == "function" then return handler(self, ...) end
	return handler
end
function Actor:addTemporaryValue() return 0 end
function Actor:removeTemporaryValue() end
function Actor:getTalentLevelRaw(id)
	if type(id) == "table" then id = id.id end
	return self.talents[id] or 0
end
function Actor:knowTalent(id)
	return self:getTalentLevelRaw(id) > 0
end
function Actor:getTalentLevel(id)
	return self:getTalentLevelRaw(id)
end
function Actor:getObjectOffslot(o)
	if o.type == "armor" and o.subtype == "shield" and self:knowTalent(self.T_STONESHIELD) then
		return "MAINHAND"
	end
	if o.dual_wieldable and self:attr("allow_any_dual_weapons") then
		return "OFFHAND"
	end
	return o.offslot
end
function Actor:slotForbidCheck(o, in_inven_id)
	local inven = self:getInven(in_inven_id)
	local id = inven and inven.id or in_inven_id
	if id == self.INVEN_MAINHAND and o.slot_forbid == "OFFHAND"
		and self:attr("allow_mainhand_2h_in_1h") then
		return false
	end
	return true
end
function Actor:updateObjectRequirements(o)
	local oldreq = rawget(o, "require")
	if not oldreq then return oldreq end
	local newreq
	local function derive()
		newreq = newreq or deep_copy(oldreq)
	end
	if o.subtype == "shield" and self:knowTalent(self.T_SKIRMISHER_BUCKLER_EXPERTISE) then
		derive()
		if newreq.stat and newreq.stat.str then
			newreq.stat.cun, newreq.stat.str = newreq.stat.str, nil
		end
	end
	if o.subtype == "shield" and self:knowTalent(self.T_AGILE_DEFENSE) then
		derive()
		if newreq.stat and newreq.stat.str then
			newreq.stat.dex, newreq.stat.str = newreq.stat.str, nil
		end
	end
	if (o.type == "weapon" or o.type == "ammo") and self:knowTalent(self.T_STRENGTH_OF_PURPOSE) then
		derive()
		if newreq.stat and newreq.stat.str then
			newreq.stat.mag, newreq.stat.str = newreq.stat.str, nil
		end
	end
	if o.subtype == "shield" and self:knowTalent(self.T_STATIC_SHOCK) then
		derive()
		if newreq.stat and newreq.stat.str then
			newreq.stat.cun, newreq.stat.str = newreq.stat.str, nil
		end
	elseif o.subtype == "steamsaw" and self:knowTalent(self.T_OVERRUN) then
		derive()
		if newreq.stat and newreq.stat.str then
			newreq.stat.dex, newreq.stat.str = newreq.stat.str, nil
		end
	elseif o.type == "armor" and self:knowTalent(self.T_MECHARACHNID_LINK) then
		derive()
		if newreq.stat and newreq.stat.str then
			newreq.stat.dex, newreq.stat.str = newreq.stat.str, nil
		end
	end
	return newreq or oldreq, oldreq
end
local function engine_can_wear(self, o, try_slot)
	local req = rawget(o, "require")
	if try_slot and try_slot ~= o.slot and try_slot ~= self:getObjectOffslot(o) then
		return nil, "wrong equipment slot"
	end
	if req then
		if req.stat then
			for s, v in pairs(req.stat) do
				if self:getStat(s) < v then return nil, "not enough stat" end
			end
		end
		if req.flag then
			for _, flag in ipairs(req.flag) do
				if type(flag) == "table" then
					local val = self:attr(flag[1])
					if not val or val < flag[2] then
						return nil, "missing " .. tostring(flag[1]) .. " (level " .. tostring(flag[2]) .. ")"
					end
				elseif not self:attr(flag) then
					return nil, "missing " .. tostring(flag)
				end
			end
		end
		if req.level and (self.level or 0) < req.level then
			return nil, "not enough levels"
		end
		if req.talent then
			for _, tid in ipairs(req.talent) do
				if type(tid) == "table" then
					if self:getTalentLevelRaw(tid[1]) < tid[2] then return nil, "missing dependency" end
				elseif not self:knowTalent(tid) then
					return nil, "missing dependency"
				end
			end
		end
	end
	if o.slot_forbid and self:slotForbidCheck(o, o.slot or try_slot) then
		local inven = self:getInven(o.slot_forbid)
		if inven and #inven > 0 then
			return nil, "cannot use currently due to an other worn object"
		end
	end
	for id, inven in pairs(self.inven) do
		local def = self.inven_def[id]
		if def and def.is_worn and not (def.infos and def.infos.ethereal) then
			for _, wo in ipairs(inven) do
				if wo.slot_forbid and self:slotForbidCheck(wo, id)
					and wo.slot_forbid == (try_slot or o.slot) then
					return nil, "cannot use currently due to an other worn object"
				end
			end
		end
	end
	local err = self:check("canWearObjectCustom", o, try_slot)
	if err then return nil, err end
	return true
end
function Actor:canWearObject(o, try_slot)
	if self:attr("forbid_arcane") and o.power_source and o.power_source.arcane then
		return nil, "antimagic"
	end
	local oldreq = rawget(o, "require")
	local newreq = self:updateObjectRequirements(o)
	o.require = newreq
	local ok, reason = engine_can_wear(self, o, try_slot)
	o.require = oldreq
	return ok, reason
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
	local o = inv[item_index]
	if o:check("on_cantakeoff", self, inv) then return false end
	return table.remove(inv, item_index)
end
function Actor:wearObject(o, replace, vocal, force_inven, force_item)
	local inv = self:getInven(force_inven)
	if not inv then return false end
	local ok = self:canWearObject(o, inv.name)
	if not ok then return false end
	if o:check("on_canwear", self, inv) then return false end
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

local function has_carried(a, o)
	return a:searchAllInventories(o) ~= nil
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

-- 7) Stat estimates show current and post-swap totals.
do
	local a = build_actor()
	local est = Actions.stat_estimates(a, { "stat:str", "stat:dex" })
	assert_eq(est["stat:str"].current, 68, "current STR includes worn gear")
	assert_eq(est["stat:str"].estimated, 88, "estimated STR uses best carried loadout")
	assert_eq(est["stat:dex"].current, 10, "current DEX with no DEX gear")
	assert_eq(est["stat:dex"].estimated, 10, "estimated DEX with no DEX gear")
end

-- 8) One-click stats auto-snapshot manual outfits only and track active result.
do
	local a = build_actor()
	local dexring = item("dexring", "FINGER", 0, { inc_stats = { [2] = 50 } })
	table.insert(a.inven[INVEN_INVEN], dexring)
	local logs = {}
	local opts = { log = function(msg) logs[#logs + 1] = msg end }

	local ok, info = Actions.select_stat(a, "stat:str", opts)
	assert(ok, "select STR succeeds")
	assert(info.snapshot_pushed, "first stat click snapshots current outfit")
	assert_eq(a:wornName(HEAD), "spare", "STR maximize equips spare")
	assert_eq(#Actions.history(a), 1, "one snapshot after first click")

	-- Switching stat while on a generated outfit must reuse the same baseline.
	ok, info = Actions.select_stat(a, "stat:dex", opts)
	assert(ok, "select DEX succeeds")
	assert(not info.snapshot_pushed, "stat switch does not push generated outfit")
	assert_eq(#Actions.history(a), 1, "still one snapshot after stat switch")
	assert_eq(a.inven[RING][1] and a.inven[RING][1].name, "dexring",
		"DEX maximize equips dex ring")
	assert_eq(a.gearmaxxing.active_metric, "stat:dex", "active metric updated")

	-- Manual gear edit then click CON: new manual outfit goes onto stack.
	local old_head = a.inven[HEAD][1]
	local manual_helm = item("manual_helm", "HEAD", 12)
	a.inven[HEAD][1] = manual_helm
	if old_head then table.insert(a.inven[INVEN_INVEN], old_head) end
	ok, info = Actions.select_stat(a, "stat:con", opts)
	assert(ok, "select CON succeeds")
	assert(info.snapshot_pushed, "manual edit causes new snapshot")
	local hist = Actions.history(a)
	assert_eq(#hist, 2, "two snapshots after manual edit")
	assert(hist[1].latest and not hist[2].latest, "history marks latest entry")

	-- Revert latest restores manual outfit and clears active stat tracking.
	assert(Actions.revert(a, opts), "revert latest succeeds")
	assert_eq(a.gearmaxxing.active_fingerprint, nil, "revert clears active fingerprint")
	assert_eq(#Actions.history(a), 2, "revert keeps stack entries")
	-- Clicking a stat while matching the top snapshot reuses it (no duplicate).
	ok, info = Actions.select_stat(a, "stat:str", opts)
	assert(ok, "select STR after revert succeeds")
	assert(not info.snapshot_pushed, "matching top snapshot is reused")
	assert_eq(#Actions.history(a), 2, "revert then stat does not duplicate snapshot")

	-- Restoring the older snapshot moves it to top and keeps history intact.
	assert(Actions.restore_snapshot(a, 2, opts), "restore older snapshot succeeds")
	assert_eq(a:wornName(HEAD), "helm", "older snapshot restores original helm")
	assert_eq(a.inven[QS_MAINHAND][1] and a.inven[QS_MAINHAND][1].name, "qs_sword",
		"older snapshot restores QS item")
	hist = Actions.history(a)
	assert_eq(#hist, 2, "older restore keeps stack length")
	assert(hist[1].latest, "restored older snapshot becomes latest")
	ok, info = Actions.select_stat(a, "stat:dex", opts)
	assert(ok, "select DEX after older restore succeeds")
	assert(not info.snapshot_pushed, "restored snapshot fingerprint matches top")
	assert_eq(#Actions.history(a), 2, "older restore then stat does not duplicate")
end

-- 9) Automatic snapshot stack is capped at 3 manual outfits.
do
	local a = build_actor()
	local opts = { log = function() return end }
	assert(Actions.select_stat(a, "stat:str", opts), "initial stat click succeeds")
	for i = 2, 5 do
		local old_head = a.inven[HEAD][1]
		a.inven[HEAD][1] = item("manual" .. i, "HEAD", 10 + i)
		if old_head then table.insert(a.inven[INVEN_INVEN], old_head) end
		assert(Actions.select_stat(a, i % 2 == 0 and "stat:con" or "stat:wil", opts),
			"manual outfit stat click succeeds")
		assert_eq(#Actions.history(a), math.min(i, 3), "stack capped at 3")
	end
end

-- 10) Antimagic excludes arcane items and swap never force-places them.
do
	local a = build_actor()
	a.attrs.forbid_arcane = 1
	a.inven[INVEN_INVEN][1] = nil -- hide spare head
	local arcane = item("arcane_orb", "HEAD", 0, {
		inc_stats = { [1] = 100 },
		power_source = { arcane = true },
		type = "armor",
	})
	table.insert(a.inven[INVEN_INVEN], arcane)
	local est = Actions.stat_estimates(a, { "stat:str" })
	assert_eq(est["stat:str"].estimated, 68, "arcane item excluded from antimagic estimate")

	local target = Loadout.snapshot(a)
	target[HEAD] = { [1] = arcane }
	local logs = {}
	local opts = { strict = false, log = function(m) logs[#logs + 1] = m end }
	assert(Swap.swap(a, target, opts), "non-strict swap leaves refused arcane item")
	assert_eq(a:wornName(HEAD), nil, "arcane item not force-placed on antimagic actor")
	assert(has_carried(a, arcane), "arcane item returned to inventory")
	local saw_reason = false
	for _, line in ipairs(logs) do
		if line:find("antimagic", 1, true) then saw_reason = true end
	end
	assert(saw_reason, "canWearObject refusal reason surfaced")

	-- Strict swap now also drops now-illegal items instead of aborting.
	local target2 = Loadout.snapshot(a)
	target2[HEAD] = { [1] = arcane }
	logs = {}
	assert(Swap.swap(a, target2, { strict = true, log = function(m) logs[#logs + 1] = m end }),
		"strict swap drops illegal arcane item")
	assert_eq(a:wornName(HEAD), nil, "strict swap does not force-place arcane item")
	assert(has_carried(a, arcane), "strict swap leaves arcane item in inventory")
end

-- 11) Spellhunt Remnants on_canwear gates arcane-knowledge actors only.
do
	local sp = item("Spellhunt Remnants", "HEAD", 0, {
		inc_stats = { [1] = 100 },
		type = "armor",
		define_as = "GAUNTLETS_SPELLHUNT",
		on_canwear = function(self, who)
			if who:attr("has_arcane_knowledge") then
				game.logPlayer(who, "Your arcane equipment or powers conflict with the gauntlets!")
				return true
			end
		end,
	})

	local arcane = build_actor()
	arcane.attrs.has_arcane_knowledge = 1
	arcane.inven[INVEN_INVEN][1] = nil
	table.insert(arcane.inven[INVEN_INVEN], sp)
	local est = Actions.stat_estimates(arcane, { "stat:str" })
	assert_eq(est["stat:str"].estimated, 68, "Spellhunt excluded for arcane actor")
	local target = Loadout.snapshot(arcane)
	target[HEAD] = { [1] = sp }
	local logs = {}
	local sp_ok, sp_err = Swap.swap(arcane, target, { log = function(m) logs[#logs + 1] = m end })
	assert(sp_ok, "Spellhunt swap refusal leaves item: " .. tostring(sp_err))
	assert_eq(arcane:wornName(HEAD), nil, "Spellhunt not equipped on arcane actor")
	local saw_refusal = false
	for _, line in ipairs(logs) do
		if line:find("refuses to be worn", 1, true) then saw_refusal = true end
	end
	assert(saw_refusal, "on_canwear refusal logged for Spellhunt")

	-- Antimagic actor can wear Spellhunt; it grants no arcane restriction.
	local anti = Actor.new()
	anti.attrs.forbid_arcane = 1
	anti.inven[HEAD][1] = sp
	local arcane_item = item("arcane_gem", "FINGER", 0, { type = "gem", power_source = { arcane = true } })
	local still_blocked = Loadout.can_wear(anti, arcane_item, "FINGER", {}, { quiet = true })
	assert(not still_blocked, "antimagic still blocks arcane items while wearing Spellhunt")

	local plain = Actor.new()
	plain.inven[HEAD][1] = sp
	local ok = Loadout.can_wear(plain, arcane_item, "FINGER", {}, { quiet = true })
	assert(ok, "wearing Spellhunt does not set forbid_arcane")
end

-- 12) Requirement fields and requirement substitutions.
do
	local function can(a, i, slot, equipped)
		return Loadout.can_wear(a, i, slot, equipped or {}, { quiet = true })
	end

	local stat_item = item("stat_gate", "HEAD", 0, { require = { stat = { str = 20 } } })
	local a = Actor.new()
	local ok, reason = can(a, stat_item, "HEAD")
	assert(not ok and reason == "not enough stat", "stat requirement enforced")
	a.stats[1] = 25
	assert(can(a, stat_item, "HEAD"), "stat requirement met")
	assert_eq(rawget(stat_item, "require").stat.str, 20, "require restored after check")

	local heavy = item("heavy", "BODY", 0, { require = { flag = { "allow_wear_heavy" } } })
	local b = Actor.new()
	assert(not can(b, heavy, "BODY"), "missing flag rejected")
	b.attrs.allow_wear_heavy = 1
	assert(can(b, heavy, "BODY"), "flag requirement met")

	local massive = item("massive", "BODY", 0, { require = { flag = { { "allow_wear_massive", 2 } } } })
	local c = Actor.new()
	c.attrs.allow_wear_massive = 1
	assert(not can(c, massive, "BODY"), "flag level rejected")
	c.attrs.allow_wear_massive = 2
	assert(can(c, massive, "BODY"), "flag level accepted")

	local lvl = item("lvl_req", "HEAD", 0, { require = { level = 60 } })
	local d = Actor.new()
	assert(not can(d, lvl, "HEAD"), "level requirement enforced")
	d.level = 60
	assert(can(d, lvl, "HEAD"), "level requirement met")

	local bow = item("bow_req", "MAINHAND", 0, { type = "weapon", require = { talent = { "T_SHOOT" } } })
	local e = Actor.new()
	assert(not can(e, bow, "MAINHAND"), "talent requirement enforced")
	e.talents.T_SHOOT = 1
	assert(can(e, bow, "MAINHAND"), "talent requirement met")

	local thick = item("thick_req", "HEAD", 0, { require = { talent = { { "T_THICK_SKIN", 5 } } } })
	local f = Actor.new()
	f.talents.T_THICK_SKIN = 3
	assert(not can(f, thick, "HEAD"), "talent level rejected")
	f.talents.T_THICK_SKIN = 5
	assert(can(f, thick, "HEAD"), "talent level accepted")

	local shield = item("shield_req", "OFFHAND", 0, {
		type = "armor", subtype = "shield", require = { stat = { str = 20 } },
	})
	local s1 = Actor.new()
	s1.stats[1] = 10
	s1.stats[5] = 20
	assert(not can(s1, shield, "OFFHAND"), "shield str requirement fails without talent")
	s1.talents.T_SKIRMISHER_BUCKLER_EXPERTISE = 1
	assert(can(s1, shield, "OFFHAND"), "buckler expertise substitutes str->cun")

	local weapon = item("weapon_req", "MAINHAND", 0, {
		type = "weapon", require = { stat = { str = 20 } },
	})
	local s2 = Actor.new()
	s2.stats[1] = 10
	s2.stats[3] = 20
	assert(not can(s2, weapon, "MAINHAND"), "weapon str requirement fails without talent")
	s2.talents.T_STRENGTH_OF_PURPOSE = 1
	assert(can(s2, weapon, "MAINHAND"), "strength of purpose substitutes str->mag")

	local orc_shield = item("orc_shield", "OFFHAND", 0, {
		type = "armor", subtype = "shield", require = { stat = { str = 20 } },
	})
	local s3 = Actor.new()
	s3.stats[1] = 10
	s3.stats[5] = 20
	assert(not can(s3, orc_shield, "OFFHAND"), "orc shield str requirement fails without talent")
	s3.talents.T_STATIC_SHOCK = 1
	assert(can(s3, orc_shield, "OFFHAND"), "static shock substitutes str->cun")

	local saw = item("steamsaw", "MAINHAND", 0, {
		type = "weapon", subtype = "steamsaw", require = { stat = { str = 20 } },
	})
	local s4 = Actor.new()
	s4.stats[1] = 10
	s4.stats[2] = 20
	assert(not can(s4, saw, "MAINHAND"), "steamsaw str requirement fails without talent")
	s4.talents.T_OVERRUN = 1
	assert(can(s4, saw, "MAINHAND"), "overrun substitutes str->dex")

	local armor = item("mech_armor", "BODY", 0, {
		type = "armor", require = { stat = { str = 20 } },
	})
	local s5 = Actor.new()
	s5.stats[1] = 10
	s5.stats[2] = 20
	assert(not can(s5, armor, "BODY"), "armor str requirement fails without talent")
	s5.talents.T_MECHARACHNID_LINK = 1
	assert(can(s5, armor, "BODY"), "mecharachnid link substitutes str->dex")
end

-- 13) Loadout-aware fixpoint unlocks gear with stats and granted talents.
do
	local a = Actor.new()
	local grant = item("str_offhand", "OFFHAND", 0, { inc_stats = { [1] = 15 } })
	local need = item("str_helm", "HEAD", 0, {
		inc_stats = { [1] = 30 }, require = { stat = { str = 25 } },
	})
	table.insert(a.inven[INVEN_INVEN], 1, need)
	table.insert(a.inven[INVEN_INVEN], 1, grant)
	local target = Loadout.select_target(a, "stat:str")
	assert(target, "select target with unlocked requirement")
	assert_eq(target[HEAD] and target[HEAD][1], need, "unlocked high-requirement item retained")
	assert_eq(target[OFFHAND] and target[OFFHAND][1], grant, "unlocking item retained")
	local est = Actions.stat_estimates(a, { "stat:str" })
	assert_eq(est["stat:str"].estimated, 55, "estimate counts unlocked item pair")

	local b = Actor.new()
	local talent_grant = item("talent_helm", "HEAD", 0, {
		inc_stats = { [1] = 5 },
		wielder = { learn_talent = { T_SHOOT = 1 } },
	})
	local bow = item("bow", "MAINHAND", 0, {
		type = "weapon", inc_stats = { [1] = 20 }, require = { talent = { "T_SHOOT" } },
	})
	table.insert(b.inven[INVEN_INVEN], 1, bow)
	table.insert(b.inven[INVEN_INVEN], 1, talent_grant)
	local target_talent = Loadout.select_target(b, "stat:str")
	assert(target_talent, "select target with gear-granted talent")
	assert_eq(target_talent[MAINHAND] and target_talent[MAINHAND][1], bow,
		"bow unlocked by gear-granted T_SHOOT")
	assert_eq(target_talent[HEAD] and target_talent[HEAD][1], talent_grant,
		"talent-granting helm retained")
end

-- 14) Slot legality, slot_forbid interactions, custom actor checks.
do
	local a = Actor.new()
	a.talents.T_STONESHIELD = 1
	local shield = item("buckler", "OFFHAND", 0, { type = "armor", subtype = "shield" })
	assert(Loadout.can_wear(a, shield, "MAINHAND", {}, { quiet = true }),
		"stoneshield allows shield in mainhand")
	local a0 = Actor.new()
	assert(not Loadout.can_wear(a0, shield, "MAINHAND", {}, { quiet = true }),
		"shield not in mainhand without stoneshield")

	local twohander = item("greatsword", "MAINHAND", 0, {
		type = "weapon", slot_forbid = "OFFHAND",
	})
	local off = item("offhand", "OFFHAND", 0, {})
	local both = { [MAINHAND] = { [1] = twohander }, [OFFHAND] = { [1] = off } }
	local b = Actor.new()
	assert(not Loadout.check_loadout(b, both), "two-hander plus offhand conflicts")
	b.attrs.allow_mainhand_2h_in_1h = 1
	assert(Loadout.check_loadout(b, both), "allow_mainhand_2h_in_1h waives slot_forbid")

	local c = Actor.new()
	c.canWearObject = function(self, o, try_slot)
		if o.type == "gem" then return nil, "custom no gems" end
		return Actor.canWearObject(self, o, try_slot)
	end
	local gem = item("gem", "FINGER", 0, { type = "gem", inc_stats = { [1] = 100 } })
	local ok, reason = Loadout.can_wear(c, gem, "FINGER", {}, { quiet = true })
	assert(not ok and reason == "custom no gems", "custom actor canWearObject override respected")

	local g = Actor.new()
	g.canWearObjectCustom = function(self, o)
		if o.type ~= "gem" then return "golem only gems" end
	end
	local orb = item("orb", "HEAD", 0, {})
	local gok, greason = Loadout.can_wear(g, orb, "HEAD", {}, { quiet = true })
	assert(not gok and greason == "golem only gems", "canWearObjectCustom respected")
end

-- 15) PSIONIC_FOCUS bypasses normal wear gates, weapons or gems only.
do
	local PF = 9
	local a = Actor.new()
	a.INVEN_PSIONIC_FOCUS = PF
	a.inven[PF] = { name = "PSIONIC_FOCUS", worn = true, max = 1, id = PF }
	a.inven_def[PF] = {
		short_name = "PSIONIC_FOCUS", name = "PSIONIC_FOCUS",
		is_worn = true, stack_limit = 1,
	}
	a.attrs.forbid_arcane = 1
	local weapon = item("tk_sword", "MAINHAND", 0, {
		type = "weapon",
		require = { stat = { str = 999 } },
		power_source = { arcane = true },
		slot_forbid = "OFFHAND",
	})
	local off = item("tk_off", "OFFHAND", 0, {})
	local loadout = { [PF] = { [1] = weapon }, [OFFHAND] = { [1] = off } }
	assert(Loadout.check_loadout(a, loadout),
		"psionic focus bypasses requirements/antimagic and clears slot_forbid")
	local armor = item("tk_armor", "BODY", 0, {})
	assert(not Loadout.check_loadout(a, { [PF] = { [1] = armor } }),
		"psionic focus rejects non-weapon/non-gem")

	table.insert(a.inven[INVEN_INVEN], weapon)
	local target = Loadout.snapshot(a)
	target[PF] = { [1] = weapon }
	assert(Swap.swap(a, target, { log = function() end }), "swap force-places psionic focus weapon")
	assert_eq(a.inven[PF][1], weapon, "weapon placed in psionic focus")
end

-- 16) Strict Revert drops a snapshot item that became illegal.
do
	local a = Actor.new()
	local arcane = item("arcane_head", "HEAD", 0, {
		inc_stats = { [1] = 40 },
		power_source = { arcane = true },
	})
	a.inven[HEAD][1] = arcane
	local logs = {}
	local opts = { log = function(m) logs[#logs + 1] = m end }
	assert(Actions.snapshot(a, opts), "snapshot illegal-later item succeeds")

	local helm = item("helm", "HEAD", 10)
	a.inven[HEAD][1] = helm
	table.insert(a.inven[INVEN_INVEN], arcane)
	a.attrs.forbid_arcane = 1
	logs = {}
	assert(Actions.revert(a, opts), "strict revert drops now-illegal item")
	assert_eq(a:wornName(HEAD), nil, "illegal snapshot item not equipped")
	assert(has_carried(a, arcane), "illegal item remains carried")
	local saw_reason = false
	for _, line in ipairs(logs) do
		if line:find("antimagic", 1, true) then saw_reason = true end
	end
	assert(saw_reason, "strict revert logs refusal reason")
end

-- 17) Worn Bikini/Mankini is never removed.
do
	local a = build_actor()
	local taken_off = false
	local bikini = item("Bikini", "BODY", 0, {
		define_as = "FUN_BIKINI",
		on_takeoff = function() taken_off = true end,
	})
	a.inven[BODY][1] = bikini
	local better_body = item("better_body", "BODY", 50)
	table.insert(a.inven[INVEN_INVEN], better_body)
	local opts = { log = function() end }

	local target = Loadout.select_target(a, "stat:str")
	assert_eq(target[BODY] and target[BODY][1], bikini, "Bikini locked in target selection")
	local est = Actions.stat_estimates(a, { "stat:str" })
	assert(est["stat:str"].estimated, "estimate with protected Bikini")
	assert(not taken_off, "selection does not take Bikini off")

	assert(Actions.snapshot(a, opts), "snapshot with Bikini succeeds")
	assert(Actions.maximize(a, "stat:str", opts), "maximize keeps protected Bikini")
	assert_eq(a.inven[BODY][1], bikini, "Bikini still worn after maximize")
	assert(not taken_off, "maximize does not take Bikini off")

	local swap_target = Loadout.snapshot(a)
	swap_target[BODY] = { [1] = better_body }
	local logs = {}
	assert(not Swap.swap(a, swap_target, { log = function(m) logs[#logs + 1] = m end }),
		"swap refuses to replace worn Bikini")
	assert_eq(a.inven[BODY][1], bikini, "Bikini preserved after refused swap")
	assert(not taken_off, "refused swap never calls Bikini takeoff")

	Actions.state(a).loadouts["empty"] = { weapon_set = false }
	assert(not Actions.apply_loadout(a, "empty", opts), "apply loadout missing Bikini refused")
	assert_eq(a.inven[BODY][1], bikini, "Bikini preserved after refused loadout apply")
	assert(not taken_off, "apply never calls Bikini takeoff")
end

-- 18) on_cantakeoff locks worn items in selection/estimates.
do
	local a = build_actor()
	local locked = item("locked_helm", "HEAD", 0, {
		inc_stats = { [1] = 1 },
		on_cantakeoff = function() return true end,
	})
	local better = item("better_helm", "HEAD", 50)
	a.inven[HEAD][1] = locked
	table.insert(a.inven[INVEN_INVEN], better)

	local target = Loadout.select_target(a, "stat:str")
	assert_eq(target[HEAD] and target[HEAD][1], locked,
		"takeoff-locked item kept in target selection")
	local est = Actions.stat_estimates(a, { "stat:str" })
	assert_eq(est["stat:str"].estimated, 59,
		"estimate counts locked item, not the inaccessible upgrade")
end

-- 19) Final swap validation drops invalid worn items with explicit reason.
do
	local a = Actor.new()
	local sp = item("Spellhunt Remnants", "HEAD", 0, {
		type = "armor",
		on_canwear = function(self, who)
			if who:attr("has_arcane_knowledge") then return true end
		end,
	})
	local sword = item("sword", "MAINHAND", 10, { type = "weapon" })
	local sword2 = item("sword2", "MAINHAND", 20, { type = "weapon" })
	a.inven[HEAD][1] = sp
	a.inven[MAINHAND][1] = sword
	table.insert(a.inven[INVEN_INVEN], sword2)
	local target = Loadout.snapshot(a)
	target[MAINHAND] = { [1] = sword2 }
	a.attrs.has_arcane_knowledge = 1
	local logs = {}
	assert(Swap.swap(a, target, { log = function(m) logs[#logs + 1] = m end }),
		"swap completes while dropping invalid retained item")
	assert_eq(a.inven[HEAD][1], nil, "invalid retained Spellhunt dropped")
	assert_eq(a:wornName(MAINHAND), "sword2", "other target item equipped")
	local saw_reason = false
	for _, line in ipairs(logs) do
		if line:find("on_canwear refused", 1, true) then saw_reason = true end
	end
	assert(saw_reason, "final validation logs on_canwear refusal reason")
end

print("test_core: all checks passed")
