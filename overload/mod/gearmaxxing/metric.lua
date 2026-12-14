-- Gearmaxxing -- metric abstraction.
--
-- v1 implements only additive stat metrics: "stat:str", "stat:dex",
-- "stat:mag", "stat:wil", "stat:cun", "stat:con", "stat:lck".  The provider
-- shape keeps non-stat metrics (spellpower, accuracy, saves, ...) possible
-- later without changing the swap engine:
--
--   {
--     id = "stat:dex",
--     label = "Dexterity",
--     stat = "dex",          -- nil for future non-stat metrics
--     additive = true,
--     read = function(actor) ... end,
--     compute = function(actor, item, proposed_loadout) ... end,
--     current = function(actor) ... end,
--     contribution = function(actor, item, proposed_loadout) ... end,
--   }
--
-- Public API for P3/UI:
--   Metric.list()
--   Metric.get(id)
--   Metric.current(actor, id)
--   Metric.contribution(actor, item, proposed_loadout, id)

local Special = require "mod.gearmaxxing.special"

local Metric = {}

local STAT_METRICS = {
	{ stat = "str", label = "Strength" },
	{ stat = "dex", label = "Dexterity" },
	{ stat = "mag", label = "Magic" },
	{ stat = "wil", label = "Willpower" },
	{ stat = "cun", label = "Cunning" },
	{ stat = "con", label = "Constitution" },
	{ stat = "lck", label = "Luck" },
}

local providers = {}
local by_id = {}

--- Register a metric provider.  Stat providers register at load; future
--- non-stat metrics can register from their own module without touching the
--- selector.  Re-registering an id replaces it in place.
function Metric.register(provider)
	if type(provider) ~= "table" or type(provider.id) ~= "string" then return false end
	if provider.additive == nil then provider.additive = false end
	local existing
	for i, p in ipairs(providers) do
		if p.id == provider.id then existing = i break end
	end
	if existing then
		providers[existing] = provider
	else
		providers[#providers + 1] = provider
	end
	by_id[provider.id] = provider
	return true
end

local function stat_number(actor, stat)
	if actor and actor["STAT_" .. stat:upper()] then return actor["STAT_" .. stat:upper()] end
	return Special.stat_id(stat)
end

local function read_stat(actor, stat)
	if not actor or not actor.getStat then return nil end
	return actor:getStat(stat_number(actor, stat))
end

local function compute_stat(actor, item, proposed_loadout, stat)
	if not item then return 0 end
	return Special.raw_stat(item, stat) + Special.bonus(actor, item, proposed_loadout, stat)
end

for _, def in ipairs(STAT_METRICS) do
	local provider = {
		id = "stat:" .. def.stat,
		label = def.label,
		stat = def.stat,
		additive = true,
	}
	provider.read = function(actor) return read_stat(actor, def.stat) end
	provider.compute = function(actor, item, proposed_loadout)
		return compute_stat(actor, item, proposed_loadout, def.stat)
	end
	-- §5.6 provider-style aliases.
	provider.current = function(actor) return Metric.current(actor, provider.id) end
	provider.contribution = function(actor, item, proposed_loadout)
		return Metric.contribution(actor, item, proposed_loadout, provider.id)
	end

	Metric.register(provider)
end

--- Ordered list of providers, suitable for a UI dropdown.
function Metric.list()
	return providers
end

--- Provider for a metric id, or nil.
function Metric.get(id)
	return by_id[id]
end

--- Current actor value for a metric.  Nil for unknown metrics.
function Metric.current(actor, id)
	local provider = by_id[id]
	if not provider or not provider.read then return nil end
	return provider.read(actor)
end

--- Additive contribution of `item` under `proposed_loadout`.
-- Unknown metrics or items return 0, matching the special map's policy.
function Metric.contribution(actor, item, proposed_loadout, id)
	local provider = by_id[id]
	if not provider or not provider.compute then return 0 end
	return provider.compute(actor, item, proposed_loadout or {})
end

--- Default metric id for a fresh character.
Metric.DEFAULT_ID = "stat:str"

return Metric
