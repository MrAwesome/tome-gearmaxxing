-- Gearmaxxing -- ToME 1.7.6 conditional item/set stat map.
--
-- Base stat contributions live in `o.wielder.inc_stats`.  A few 1.7.6 items
-- add more stats dynamically: race-gated `on_wear` bonuses, antimagic
-- `on_wear` bonuses, set completion bonuses, and Psiblades multiplying a worn
-- mindstar's WIL/CUN.  This module knows those cases.
--
-- Two important rules:
--   * Bonuses are evaluated against the *proposed* loadout, never the current
--     gear (except for actor-level conditions such as race/antimagic/psiblades).
--   * A currently-worn special item already has its conditional bonuses applied
--     to its `wielder` table (via `specialWearAdd`, `specialSetAdd`, and
--     `checkMindstar`).  `raw_stat` subtracts those temporary values so callers
--     always work from the item's unmutated base contribution.
--
-- Unknown items simply contribute nothing beyond their raw `wielder.inc_stats`.

local Special = {}

-- Stat order from mod/load.lua:183-189 (str, dex, mag, wil, cun, con, lck).
-- These numeric ids are what `wielder.inc_stats` uses in 1.7.6.
local STAT_IDS = { str = 1, dex = 2, mag = 3, wil = 4, cun = 5, con = 6, lck = 7 }
Special.STAT_IDS = STAT_IDS

function Special.stat_id(name)
	return STAT_IDS[name]
end

--- Stable identity for an item.  `define_as` and `image` are not localized;
--- `name` is only a last-resort fallback for unusual entities.
function Special.identity(o)
	if type(o) ~= "table" then return nil end
	return o.define_as or o.image or o.name or "?"
end

-- 1.7.6 conditional stat sources.  Keys are `Special.identity()` values.
-- `cond` is one of:
--   { race = "Dwarf" }        -- actor.descriptor.race
--   { antimagic = true }      -- actor:attr("forbid_arcane")
--   { partner = "IDENTITY" }  -- another piece worn in the same proposed loadout
local RULES = {
	-- Helm of the Dwarven Emperors: on_wear Dwarf bonus (world-artifacts.lua:827).
	["object/artifact/helm_of_the_dwarven_emperors.png"] = {
		{ cond = { race = "Dwarf" }, stats = { con = 10, mag = 6, wil = 7 } },
	},

	-- Dragon-helm of Kroltar set completion (world-artifacts.lua:1117-1121).
	-- Applied once, to the helm, matching on_set_complete.
	HELM_KROLTAR = {
		{ cond = { partner = "SCALE_MAIL_KROLTAR" }, stats = { lck = 14 } },
	},

	-- Crown of Command: on_wear Halfling bonus (world-artifacts.lua:1155).
	["object/artifact/crown_of_command.png"] = {
		{ cond = { race = "Halfling" }, stats = { cun = 7, str = 7 } },
	},

	-- Vestments of the Conclave: on_wear Human bonus (world-artifacts.lua:1365).
	CONCLAVE_ROBE = {
		{ cond = { race = "Human" }, stats = { mag = 3, cun = 9 } },
	},

	-- Crude Iron Battle Axe of Kroll: on_wear Dwarf bonus (world-artifacts.lua:1583).
	["object/artifact/crude_iron_battleaxe_of_kroll.png"] = {
		{ cond = { race = "Dwarf" }, stats = { con = 7, dex = 7 } },
	},

	-- Pick of Dwarven Emperors: on_wear Dwarf bonus (world-artifacts.lua:2235).
	["object/artifact/pick_of_dwarven_emperors.png"] = {
		{ cond = { race = "Dwarf" }, stats = { str = 5, con = 5 } },
	},

	-- Guidance: on_wear antimagic bonus (world-artifacts-maj-eyal.lua:438).
	["object/artifact/guidance.png"] = {
		{ cond = { antimagic = true }, stats = { wil = 6, cun = 6, con = 6 } },
	},

	-- Orc Feller: on_wear Halfling bonus (world-artifacts-maj-eyal.lua:520).
	["object/artifact/dagger_orc_feller.png"] = {
		{ cond = { race = "Halfling" }, stats = { cun = 6, lck = 25 } },
	},

	-- Witch-Bane: on_wear antimagic bonus (world-artifacts-maj-eyal.lua:1010).
	["object/artifact/sword_witch_bane.png"] = {
		{ cond = { antimagic = true }, stats = { wil = 6, cun = 6 } },
	},

	-- Prox's Lucky Halfling Foot: on_wear Halfling penalty
	-- (boss-artifacts-maj-eyal.lua:1674).  Net LCK is +5 base - 10 = -5.
	LUCKY_FOOT = {
		{ cond = { race = "Halfling" }, stats = { lck = -10 } },
	},

	-- The Gaping Maw: on_wear antimagic bonus (boss-artifacts.lua:221).
	GAPING_MAW = {
		{ cond = { antimagic = true }, stats = { str = 6, wil = 6 } },
	},

	-- Crown of Eternal Night set completion
	-- (data/zones/ancient-elven-ruins/objects.lua:107).  Applied once, to the
	-- crown, matching on_set_complete.
	CROWN_ETERNAL_NIGHT = {
		{ cond = { partner = "BINDINGS_ETERNAL_NIGHT" }, stats = { cun = 10 } },
	},
}

local function actor_attr(actor, name)
	if not actor or not actor.attr then return nil end
	return actor:attr(name)
end

local function race_is(actor, race)
	return actor and actor.descriptor and actor.descriptor.race == race
end

local function inven_is_worn(actor, inven_id)
	if not actor or not actor.getInven then return true end -- test/mock fallback
	local inven = actor:getInven(inven_id)
	return not not (inven and inven.worn)
end

--- Is `identity` present in a worn slot of the proposed loadout?
function Special.has_worn(actor, proposed_loadout, identity)
	if not proposed_loadout or not identity then return false end
	for inven_id, slots in pairs(proposed_loadout) do
		if type(inven_id) == "number" and type(slots) == "table" and inven_is_worn(actor, inven_id) then
			for _, o in pairs(slots) do
				if o and Special.identity(o) == identity then return true end
			end
		end
	end
	return false
end

local function condition_active(actor, proposed_loadout, cond)
	if cond.race then return race_is(actor, cond.race) end
	if cond.antimagic then return not not actor_attr(actor, "forbid_arcane") end
	if cond.partner then return Special.has_worn(actor, proposed_loadout, cond.partner) end
	return false
end

function Special.is_mindstar(o)
	return type(o) == "table" and o.subtype == "mindstar"
end

local function psiblade_mult(actor)
	if not actor_attr(actor, "psiblades_active") then return nil end
	local talent
	if actor.getTalentFromId and actor.T_PSIBLADES then
		talent = actor:getTalentFromId(actor.T_PSIBLADES)
	end
	if talent and talent.getPowermult then
		local level = actor.getTalentLevel and actor:getTalentLevel(talent) or actor_attr(actor, "psiblades_active")
		local ok, mult = pcall(talent.getPowermult, actor, talent, level)
		if ok and type(mult) == "number" and mult > 0 then return mult end
	end
	-- Formula from data/talents/gifts/mindstar-mastery.lua:37.
	local level = actor_attr(actor, "psiblades_active")
	if type(level) == "number" then return 1.076 + 0.324 * math.sqrt(level) end
	return nil
end

local function temp_value(item, id)
	if item.getTemporaryValue then return item:getTemporaryValue(id) end
	return item.compute_vals and item.compute_vals[id]
end

-- Subtract one temporary `wielder.inc_stats` delta from `value`.
local function subtract_stat_delta(item, stat_num, stat_name, prop, id, value)
	if type(prop) ~= "table" or #prop ~= 2 then return value end
	if prop[1] ~= "wielder" or prop[2] ~= "inc_stats" then return value end
	local delta = temp_value(item, id)
	if type(delta) == "table" then
		return value - (delta[stat_num] or delta[stat_name] or 0)
	elseif type(delta) == "number" then
		return value - delta
	end
	return value
end

--- Unmutated base `wielder.inc_stats` value for one stat.
-- Removes any temporary deltas already applied because the item is currently
-- worn (race/antimagic/set bonuses and Psiblades).  Returns 0 for unknown.
function Special.raw_stat(item, stat_name)
	if type(item) ~= "table" or type(stat_name) ~= "string" then return 0 end
	local stat_num = STAT_IDS[stat_name]
	local inc = item.wielder and item.wielder.inc_stats
	local value = 0
	if inc then value = inc[stat_num] or inc[stat_name] or 0 end
	if value == 0 and not inc then return 0 end

	if type(item._special_wear) == "table" then
		for prop, id in pairs(item._special_wear) do
			value = subtract_stat_delta(item, stat_num, stat_name, prop, id, value)
		end
	end

	if type(item._special_set) == "table" then
		for key, entry in pairs(item._special_set) do
			if type(key) == "table" then
				value = subtract_stat_delta(item, stat_num, stat_name, key, entry, value)
			elseif type(entry) == "table" then
				for prop, id in pairs(entry) do
					value = subtract_stat_delta(item, stat_num, stat_name, prop, id, value)
				end
			end
		end
	end

	if type(item.__psiblade_data) == "table" then
		for _, entry in ipairs(item.__psiblade_data) do
			if type(entry) == "table" then
				value = subtract_stat_delta(item, stat_num, stat_name, entry[1], entry[2], value)
			end
		end
	end

	return value
end

--- Conditional extra stat contribution for `item`, evaluated against
--- `proposed_loadout`.  Does not include the raw `wielder.inc_stats` value.
-- Returns 0 for unknown items/stats or inactive conditions.
function Special.bonus(actor, item, proposed_loadout, stat_name)
	if type(item) ~= "table" or type(stat_name) ~= "string" then return 0 end

	local total = 0
	local rules = RULES[Special.identity(item)]
	if rules then
		for _, rule in ipairs(rules) do
			if condition_active(actor, proposed_loadout, rule.cond) then
				total = total + (rule.stats[stat_name] or 0)
			end
		end
	end

	-- Psiblades: checkMindstar multiplies a worn mindstar's WIL/CUN
	-- `inc_stats` by getPowermult (Actor.lua:4889-4893).
	if (stat_name == "wil" or stat_name == "cun") and Special.is_mindstar(item) then
		local mult = psiblade_mult(actor)
		if mult and mult ~= 1 then
			total = total + Special.raw_stat(item, stat_name) * (mult - 1)
		end
	end

	return total
end

return Special
