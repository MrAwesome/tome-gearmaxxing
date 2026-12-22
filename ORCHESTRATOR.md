# Gearmaxxing — Build Brief for an Orchestrator Agent

Status: implemented (P0–P7); core flow basically verified in-game (Snapshot →
Maximize → Revert, including equip-requirement ordering). Design decisions from
chat are folded in.
Target addon dir: `~/code/addon-testing/tome-gearmaxxing/` (this directory).
Primary target: **ToME 1.7.6**.

Source references:
- Installed 1.7.6 code: `~/t-engine4-linux64-1.7.6/game/modules/tome-1.7.6.team`
  (ToME) and `~/t-engine4-linux64-1.7.6/game/engines/te4-1.7.6.teae` (engine).
  Both are zip/team archives; extract them for grepping:
  ```sh
  unzip -q ~/t-engine4-linux64-1.7.6/game/modules/tome-1.7.6.team -d /tmp/tome176
  unzip -q ~/t-engine4-linux64-1.7.6/game/engines/te4-1.7.6.teae -d /tmp/engine176
  ```
- Working checkout: `~/code/t-engine4` (`game/engines/default/` = engine,
  `game/modules/tome/` = ToME, `game/addons/tome-*` = DLCs). It is now checked out at
  tag `tome-1.7.6` (`624a673...`), so its line numbers match the installed 1.7.6 package.
  ToME paths in the checkout are `game/modules/tome/class/...`; the extracted package
  uses `mod/class/...`.
- Paths and line numbers below refer to the extracted 1.7.6 package: ToME paths start
  with `mod/...`; engine paths start with `engine/...`. In the checkout, ToME paths are
  `game/modules/tome/class/...` (no `mod/` component); line numbers match the 1.7.6 tag.

## 1. Product goal

A ToME addon that lets the player:

1. Pick one target metric. For v1 this is a stat: `str`, `dex`, `con`, `mag`, `wil`,
   `cun`, or `lck`. Design the metric layer so spellpower, physical power, mindpower,
   combat damage, accuracy, saves, etc. can be added later without rewriting the swap
   engine.
2. Hit **Snapshot** — save the current loadout.
3. Hit **Maximize** — for every worn slot, equip whichever carried item gives the
   highest value of the selected metric in that slot.
4. Hit **Revert** — restore the exact snapshot from step 2.

Use case: temporarily stat-stack to satisfy a talent/stat check (e.g. learning something
that needs 50 dex), then revert.

Saved loadouts are wanted soon: save the current loadout under a name, change gear
freely, then apply the saved loadout later. Same data model and swap engine as
Snapshot/Revert; only UI and persistence are extra. Do the core flow first, then the UI
(P7).

Both directions (maximize and revert) may need to solve an equipment-requirement ordering
problem. That is the main technical risk, and it is solvable — see §5.3.

## 2. What the orchestrator is being asked to do

Produce a working, installable addon (`.teaa`-able directory or `init.lua` folder), plus
short in-game test instructions. Suggested phases:

| Phase | Work | Can parallelize |
|-------|------|-----------------|
| P0 | Read §4 facts, confirm no contradictions against 1.7.6 source | no |
| P1 | Skeleton: `init.lua`, `hooks/load.lua`, keybind, dialog stub | yes, after P0 |
| P2 | `metric.lua` + `special.lua` + `loadout.lua`: candidate enumeration, conditional-stat map, target selection | yes, after P0 |
| P3 | `swap.lua`: unequip-all, ordered equip, force+validate, fixups, energy cost | yes, after P0 |
| P4 | Revert (thin: swap engine reused with snapshot as target) | after P3 |
| P5 | Dialog + keybind wiring, log messages, selection persistence | after P1/P2 |
| P6 | Review pass: edge cases §6, fairness §7, static/headless checks §8 | after P4/P5 |
| P7 | Saved-loadout UI (wanted soon; can follow P6, not before core is stable) | after P6 |

Implementation status: P0–P7 complete. Basic in-game verification done (simple
Snapshot/Maximize/Revert and gear with requirements); the full §8 checklist is
not yet done. `actions.lua` is the UI-agnostic Snapshot/Maximize/Revert and
saved-loadout layer; it is not a second swap engine.

Keep P2 and P3 in separate files with a narrow interface so two agents can work without
touching the same file. Nobody edits `init.lua` except the P1 owner; later phases request
fields through the orchestrator.

Do **not** ask the user to run the game for every change. A real 1.7.6 binary exists on
this machine (§8), so use headless load tests and Lua-level unit tests while developing.
Batch only the human-visible checks at the end.

## 3. Addon layout (follow existing addons in `~/code/addon-testing/`)

Pattern is taken from `tome-automatic-transmission` and `tome-talent-groups`.

```
tome-gearmaxxing/
  init.lua
  hooks/load.lua
  overload/mod/gearmaxxing/loadout.lua   -- worn + QS slots, snapshot, candidate enumeration
  overload/mod/gearmaxxing/metric.lua    -- metric abstraction; v1 = additive stats
  overload/mod/gearmaxxing/special.lua   -- 1.7.6 conditional item/set-stat map
  overload/mod/gearmaxxing/swap.lua      -- ordered equip, force, validate, rollback
  overload/mod/gearmaxxing/actions.lua   -- Snapshot/Maximize/Revert orchestration
  overload/mod/gearmaxxing/config.lua    -- keybind/UI constants and future options
  overload/mod/dialogs/GearmaxxingDialog.lua
  tests/test_core.lua                    -- headless Lua regression harness
  README.md
```

- `overload/` is mounted at `/`, so `require "mod.gearmaxxing.swap"` resolves.
- `data/` is mounted at `/data-<short_name>`; you do **not** need it unless adding a
  keybind definition file. Use `KeyBind:defineAction` from Lua instead (see below).
- `superload/` only if genuinely overriding a method. Prefer hooks; nothing here needs a
  superload for v1.
- No separate `revert.lua` is needed; Revert is a function that calls the same swap
  engine with the snapshot as target.
- T-Engine's addon scanner only picks up directories whose name starts with the module
  short name (`tome-`) or `.teaa`/`.teaac` archives. For local testing, symlink or copy
  this directory to `~/t-engine4-linux64-1.7.6/game/addons/tome-gearmaxxing`; the
  `short_name` inside `init.lua` stays `gearmaxxing`.

`init.lua` fields (see `tome-talent-groups/init.lua`):

```lua
long_name = "Gearmaxxing"
short_name = "gearmaxxing"
for_module = "tome"
version = {1,7,6}
addon_version = {1,0,0}
weight = 100
author = {...}
description = [[...]]
tags = {"equipment", "utility"}
overload = true
hooks = true
```

Keybind registration pattern (copy from `tome-talent-groups/hooks/load.lua`):

```lua
class:bindHook('ToME:load', function(self, data)
  KeyBind:defineAction {
    default = { 'sym:_g:true:true:false:false' }, -- Ctrl+Shift+G
    type = 'GEARMAXXING',
    group = 'miscellaneous',
    name = 'Gearmaxxing loadout swap',
  }
end)

class:bindHook('ToME:runDone', function(self, data)
  game.key:addBinds {
    GEARMAXXING = function()
      local p = game.player
      if not p or p.dead then return end
      local D = require('mod.dialogs.GearmaxxingDialog')
      game:registerDialog(D.new(game))
    end,
  }
end)
```

Keybind string order is `sym:<key>:<ctrl>:<shift>:<alt>:<meta>`. Guard: `game.player`
may be nil before a character is loaded.

## 4. Engine facts (verified, cite these, don't re-derive)

### Requirements
- Reqs are checked **only when wearing**, in
  `engine/interface/ActorInventory.lua:414` `canWearObject`, which calls
  `self:getStat(s)` (`engine/interface/ActorStats.lua:123`). `getStat` adds
  `self.inc_stats`, so worn gear counts toward requirements.
- Nothing re-validates already-worn gear. `Actor:onStatChange` (`mod/class/Actor.lua:4083`)
  updates life, heal mod, DEX crit immunity, WIL resources, and STR encumbrance only.
  Stat loss never auto-unequips. An illegal-looking intermediate state is harmless; only
  the final worn set matters.
- ToME overrides `Actor:canWearObject` (`mod/class/Actor.lua:5058`) → it rewrites
  `o.require` via `Actor:updateObjectRequirements` (`:5032`) for Buckler Expertise
  (str→cun), Agile Defense (str→dex), Strength of Purpose (str→mag). **Never** read
  `o.require` directly for validation; always call `player:canWearObject(o, slot)`.
- `Actor:canWearObject` also rejects antimagic (`forbid_arcane` + `power_source.arcane`,
  `mod/class/Actor.lua:5058`).
- Req fields: `require.stat`, `require.flag` (armour/shield training attrs),
  `require.level`, `require.talent`.

### Inventory
- Worn slots are whatever `inven.worn` is true for; enumerate `player.inven`, do not
  hardcode. Slots are defined at `mod/load.lua:120-139`; per-actor maxes at
  `data/birth/descriptors.lua:56`: `MAINHAND=1, OFFHAND=1, FINGER=2, NECK=1, LITE=1,
  BODY=1, HEAD=1, CLOAK=1, HANDS=1, BELT=1, FEET=1, TOOL=1, QUIVER=1`, plus
  `PSIONIC_FOCUS` (added when a Mindslayer/psionic talent with `autolearn_mindslayer` is
  learned, `mod/class/Actor.lua:5144-5157`; `infos.etheral=true`) and `GEM` (only for
  classes that add it to `body`; max can be 2+).
- `QS_*` (`QS_MAINHAND`, `QS_OFFHAND`, `QS_PSIONIC_FOCUS`, `QS_QUIVER`) are
  `is_worn=false` but `is_shown_equip=true`: they are the inactive weapon set, i.e.
  storage. Include their contents as **candidate sources** for active slots, and include
  them in snapshots so Revert puts items back in the right QS slot. `removeObject` /
  `addObject` do not call `onWear`/`onTakeoff` for non-worn invens
  (`ActorInventory.lua:274-313`), so QS items provide no stats while stored.
- `SWIFT_HANDS` is also `is_worn=false`; keep excluding it from candidate search and
  snapshots in v1.
- **Slots can hold more than one item** (`FINGER=2`, some `GEM` bodies). Snapshot and
  target maps must be keyed by `(inven_id, index)`, not just `inven_id`.
- `Object:wornInven()` (`engine/Object.lua:104`) returns inven id for `o.slot`.
- `wearObject(o, replace, vocal, force_inven, force_item)` — `ActorInventory.lua:512`;
  returns `true`/stack, or the replaced object.
- `takeoffObject(inven_id, item)` — `:570`.
- `addObject(inven_id, o, no_unstack, force_item)` — `:138`. **Does not check
  requirements.** It *does* call `self:onWear()` when `inven.worn` (`:184`), so set
  bonuses, `wielder` temp values, cursed/antimagic side-effects all still apply.
- `canAddToInven(id)` — `:114`. Main inventory has `max=1000`
  (`data/birth/descriptors.lua:56`), so a full pack is not a normal-gameplay concern.
  Keep one cheap guard before touching anything, but do not build UI around it.
- `Object:getName{no_count=true, do_color=true}` for log strings.
- 1.7.6 `canWearObject` contains leftover debug `print`s at `ActorInventory.lua:472,474`.
  Expect log noise when validating many candidates; do not treat it as an addon bug.

### Side effects to replicate (because we bypass `doWear`)
`Actor:doWear` (`mod/class/Actor.lua:8007`) / `doTakeoff` (`:8074`) guard and clean up:
- guards: `no_inventory_access`, `self:attr("sleep")` without `lucid_dreamer`,
  `self:attr("no_equipment_changes")` (log and abort, same wording is fine).
- energy: `doTakeoff` calls `useEnergy()` per takeoff unless `quick_wear_takeoff` (and
  `quick_wear_takeoff_disable` is not set). `doWear` calls `useEnergy()` only when an
  existing item is replaced (`ro` is truthy); wearing into an empty slot is free. Both
  set `EFF_SWIFT_HANDS_CD` when quick. This is the basis for the "manual-equivalent"
  cost in §7.
- `actorCheckSustains(true)` (`:4429`) — sustains fail and get switched off when stats drop.
- `breakReloading()`, `breakStepUp()`, `breakLightningSpeed()` (`:6650`, `:6677`, `:6686`).
- `checkTwoHandedPenalty()` (`:4846`).
- `sortInven()`, `self.changed = true`.
- `onWear` plays `actions/wear` and `onTakeoff` plays `actions/takeoff` when
  `self == game.player` (`mod/class/Actor.lua:4714`, `:4843`). Set
  `player:attr("no_sound", 1)` around the operation and decrement after, or accept the
  noise.
- Tinker auto-switch (`doWear` lines 8041-8056) — v1: leave tinkers attached to their
  host item; they travel with it. Do not attempt `doTakeoffTinker`.
- `Object:on_cantakeoff` (Fanged Collar, cults cursed items) — `takeoffObject` refuses
  (`ActorInventory.lua:575`). Abort cleanly, restore what was already moved.
- `Object:on_canwear(self, inven)` — `wearObject` refuses (`ActorInventory.lua:533`).
  Do not force past it: drop that candidate with a log line and continue, or abort if it
  is a snapshot item that cannot be restored. `on_canwear` is not part of
  `canWearObject`, so final validation must check it separately.
- Some classes block equipment changes with `no_equipment_changes` (e.g. while
  transformed). Respect it.

### Two-handers and dual wield
- Two-handers set `slot_forbid = "OFFHAND"` (`2hswords.lua:23` etc.) and
  `canWearObject` refuses if OFFHAND is occupied (`ActorInventory.lua:460-478`), plus
  the reverse check that no worn item forbids the target slot.
- Offhand only accepts offslot items; `getObjectOffslot(o)` (`:496`) may differ from
  `o.slot`. Dual-wielding a second weapon needs the relevant talent, enforced by
  `canWearObject`, so just let it fail and treat as "cannot equip" (do not force it).
- `checkTwoHandedPenalty()` must run after a forced two-hander + offhand state.
- Target selection must treat MAINHAND/OFFHAND as a pair: compare "best 2H + empty
  offhand" against "best 1H + best offhand" (and empty combinations), rather than
  greedily picking each slot.

### Stats
- Gear stat bonuses live in `wielder.inc_stats[Stats.STAT_X]`, e.g. Shantiz the
  Stormblade gives `+20 dex` (`world-artifacts.lua:7009`) and requires `dex=30`
  (`:6963`). Read `o.wielder.inc_stats[...]` for candidate ranking.
- Stat IDs/names are defined at `mod/load.lua:183-190`: `str, dex, mag, wil, cun, con,
  lck`. Luck starts at 50 and can be negative.
- Some items add stats dynamically in `on_wear` / set bonuses (`specialWearAdd`,
  `specialSetAdd`, e.g. Vestments of the Conclave `world-artifacts.lua:1360-1369`;
  `set_list` machinery in `Actor:onWear`/`onTakeoff`, `mod/class/Actor.lua:4549-4844`).
  Ranking by the raw field alone will miss these. Use the 1.7.6 `special.lua` map in
  §5.2, which covers every known conditional stat source in the base game and DLCs.
- Psiblades (`Actor:checkMindstar`, `mod/class/Actor.lua:4859-4900`) temporarily multiply
  a mindstar's WIL and CUN `inc_stats` by `getPowermult` while the talent is active.
  The map must account for this; do not just read the mutated `wielder` table blindly.

## 5. Core algorithms

### 5.1 Data model / persistence

Per character, saved with the actor (actor tables are serialized; object references are
restored as entity references — verify with one in-game save/load test):

```lua
player.gearmaxxing = {
  metric = "stat:dex",             -- v1 metric id; future-proofs non-stat metrics
  stat = "dex",                    -- convenience mirror for v1 UI
  snapshot = {                     -- current Snapshot; overwritten by next Snapshot
    [player.INVEN_FINGER] = { [1] = ring1, [2] = ring2 },
    [player.INVEN_BODY] = { [1] = body },
    [player.INVEN_QS_MAINHAND] = { [1] = weapon2 },
    -- one leaf per occupied worn OR QS slot; absent slot/index means "empty"
  },
  snapshot_time = ...,             -- optional, for debug logging
  weapon_set = false,              -- player.off_weapon_slots at snapshot time
  loadouts = {                     -- saved loadouts; same snapshot shape
    ["boss fight"] = { ... },
  },
}
```

Rules:
- Store every occupied slot that should be restored: all worn slots (`inven.worn == true`)
  **and** all QS_* storage slots, keyed by `(inven_id, index)`. This is mandatory for two
  rings, multi-gem bodies, and putting weapon-set-2 items back where they belong.
- Do not snapshot the main inventory (`INVEN`) or `SWIFT_HANDS`. Displaced items can live
  in the main inventory; snapshot targets are enough to put them back.
- Save `player.off_weapon_slots` with the snapshot and restore it on Revert so the
  Main Set / Off Set UI flag matches the restored QS contents. Direct assignment is fine;
  it is only a display/selection flag (`Actor:quickSwitchWeapons`, `mod/class/Actor.lua:4541`).
- On load/use, validate every stored object: it must still be physically present in some
  inventory (`player:searchAllInventories(o)` or `itemPosition`). Drop entries that failed
  (sold, destroyed, transmogrified, placed in transmog chest). Do **not** use
  `game:hasEntity(o)` as the liveness test: ordinary objects return `canAct() == false`, so
  the engine never registers them in `game.entities` and `hasEntity` is nil for valid
  carried items.
- Snapshot is overwritten by the next "Snapshot" press. Show a confirmation/log so the
  player notices.
- Each object may appear at most once in a snapshot/loadout target; assert instead of
  duplicating an object reference.
- Saved loadouts are just named snapshots with the same validation and swap path. Do not
  invent a second format.

### 5.2 Target selection ("best item per slot")

The v1 metric is **additive stat contribution**, so per-slot greedy is a good base, but
sets, armor/ego interactions, psiblades, and mainhand/offhand require a little more care.

Build a candidate list per worn slot index:

```lua
-- per (inven_id, index): choose carried, wearable candidate with max
-- effective_stat(actor, o, proposed_loadout, stat_id)
```

`effective_stat` = base `o.wielder.inc_stats[stat_id]` plus the 1.7.6 conditional map,
evaluated against the **proposed** loadout (not the current one). Include an "empty"
candidate with value `0` so Maximize can leave a slot empty.

Then improve the initial greedy solution:

1. Seed with the best independent candidate per slot (or with the current loadout).
2. Enumerate MAINHAND/OFFHAND pairs explicitly:
   - best two-hander + empty offhand;
   - best one-hander + best offhand;
   - one-handed only;
   - empty mainhand + offhand, if legal.
   Pick the highest-scoring legal pair. Let final validation catch talent-specific
   rejections (missing dual-wield talent, etc.).
3. Coordinate ascent: for each slot/index, try each candidate (including empty), keep the
   replacement if it improves the total metric, repeat until no improvement. This handles
   the fact that set bonuses depend on the whole worn set.
4. For multi-index slots (`FINGER`, `GEM`), assign the top N **distinct objects**; never
   place the same object in two slots.
5. Ties: prefer the item already worn, then higher `material_level`, then alphabetical
   for determinism.
6. Evaluate known set-complete candidates explicitly if coordinate ascent alone can get
   stuck (only two 1.7.6 sets grant stats: Kroltar and Eternal Night). If a set pair is
   not currently worn, seed a candidate loadout with the whole set before climbing.

Candidate sources: the main inventory plus all `QS_*` storage slots. Items already worn are
represented by the current candidate for their own slot. Excluded entirely: `__transmo`
items, items in `SWIFT_HANDS`, and items that fail final end-state validation (§5.3). Do
**not** pre-filter candidates with `canWearObject` against current stats; a target item may
only become wearable after other target items are equipped. Final validation is
authoritative. For pair rejection, let validation drop the offender and log it.

QS items are normal candidates for active slots. Build the Maximize target like this:
- active/worn slots: chosen best items;
- each `QS_*` slot: keep its current object unless that exact object was chosen for an
  active slot, in which case target that QS slot as empty.
Unused QS items stay where they are. Do not move displaced active items into QS; send them
to the main inventory. Revert restores QS contents from the snapshot, so "where it belongs"
is preserved without using QS as overflow.

PSIONIC_FOCUS is the exception: Telekinetic Grasp accepts any carried `weapon` or `gem`
regardless of its normal requirements (`data/talents/psionic/other.lua:29,32-74`). For the
PF slot, enumerate `o.type == "weapon" or o.type == "gem"` and do **not** filter by
`canWearObject`; place the winner with `addObject`, and skip normal final validation for
that slot. This is a real stat-stacking opportunity, not a bug.

#### 5.2.1 1.7.6 conditional-stat map

`special.lua` should be a small table/function map keyed by a stable item identity
(`o.define_as or o.image or o.name`). It returns the extra stat contribution under the
actor/proposed-loadout conditions. Base `wielder.inc_stats` is still read from the item;
the map only adds/removes the conditional part.

Known stat-affecting specials in 1.7.6:

| Item / set | Condition | Extra stats |
|------------|-----------|-------------|
| Helm of the Dwarven Emperors | race == Dwarf | CON +10, MAG +6, WIL +7 |
| Dragon-helm of Kroltar (`HELM_KROLTAR`) + `SCALE_MAIL_KROLTAR` | both worn | LCK +14 |
| Crown of Command | race == Halfling | CUN +7, STR +7 |
| Vestments of the Conclave (`CONCLAVE_ROBE`) | race == Human | MAG +3, CUN +9 |
| Crude Iron Battle Axe of Kroll | race == Dwarf | CON +7, DEX +7 |
| Pick of Dwarven Emperors | race == Dwarf | STR +5, CON +5 |
| Guidance | `forbid_arcane` | WIL +6, CUN +6, CON +6 |
| Orc Feller | race == Halfling | CUN +6, LCK +25 |
| Witch-Bane | `forbid_arcane` | WIL +6, CUN +6 |
| Prox's Lucky Halfling Foot (`LUCKY_FOOT`) | race == Halfling | LCK −10 |
| The Gaping Maw (`GAPING_MAW`) | `forbid_arcane` | STR +6, WIL +6 |
| Crown of Eternal Night + Bindings of Eternal Night | both worn | CUN +10 |
| Any mindstar | Psiblades active | multiply WIL/CUN `inc_stats` by `getPowermult(actor, talent)` |

Set bonuses are applied once to the item that defines `on_set_complete` (Kroltar helm,
Eternal Night crown); do not add the bonus to both set pieces.

Important implementation caveat: if an item is currently worn, its `wielder` table
already contains the effects of `specialWearAdd`, `specialSetAdd`, and Psiblades. Subtract
the map's currently-active extras (or divide by the Psiblades multiplier) to recover the
raw contribution before applying the proposed-loadout extras. Add a regression test that
`Snapshot → Maximize → Snapshot` is idempotent and does not inflate stats.

Forward compatibility: unknown items use their raw `wielder.inc_stats` only. If a future
version changes a special item, either update the map or gate an optional trial-wear
measurement fallback behind a config flag (not default in v1). Never let an unknown
`on_wear` side effect silently corrupt the snapshot.

Trial-wear measurement is **not** the v1 default. If enabled later, suppress sound, skip
energy, wrap in `pcall`, and restore the loadout immediately. The 1.7.6 map is the
supported path.

### 5.3 Swap engine (used by both Maximize and Revert)

```lua
swap(player, target, opts)
-- target = { [inven_id] = { [index] = obj or false } }
-- includes both worn slots and QS_* storage slots.
-- false/nil means "leave empty"; opts = { allow_force = true, charge = true }
```

1. Preconditions (§4 guards), `player.dead` check, and one cheap inventory-capacity
   guard. Capture `original = current loadout` as a target-shaped table (worn + QS).
2. Storage preparation (non-worn QS slots): for each QS slot whose current object differs
   from its target, `removeObject(inven_id, index)` and move the item to the main
   inventory. This also frees any QS item selected for an active slot so the equip loop
   can use it. QS moves do not call `onWear`/`onTakeoff`; energy is handled by the
   quick-switch billing rule in §7 (one quick-switch action if QS is touched, no
   double-charge for items moved by that switch).
3. Unequip active slots: for every worn, non-empty slot/index whose object is not the exact
   target at that exact index:
   - `takeoffObject(inven_id, index)` and `addObject(INVEN_INVEN, o)`;
   - if takeoff fails (`on_cantakeoff`) → rollback, abort;
   - count a billable takeoff for §7.
4. Equip loop (fixpoint):
   ```
   repeat
     progress = false
     for (inven_id, index), want in target do
       local inven = player:getInven(inven_id)
       if inven.worn and want and not equipped_at(want, inven_id, index) then
         -- free the target slot if something else sits there
         if slot occupied then move it to INVEN_INVEN end
         local ok = player:wearObject(want, false, false, inven_id, index)
         if ok then progress = true end
       end
     end
   until not progress
   ```
   `wearObject`/`canWearObject` take the slot **name** (`player:getInven(inven_id).name`),
   not the numeric inventory id, whenever a slot argument is needed.
5. Stuck active items: for each remaining `want` (with `local inven = player:getInven(inven_id)`
   and `local slot_name = inven.name`):
   - if it is a PSIONIC_FOCUS target, `addObject(inven_id, want, nil, index)` directly
     (Telekinetic Grasp bypasses normal restrictions);
   - else if `player:canWearObject(want, slot_name)` passes now, retry once;
   - else if `want:check("on_canwear", player, inven)` refuses, drop it with a log line
     (do not force past an explicit refusal);
   - else `addObject(inven_id, want, nil, index)` — bypass: reqs are only checked at wear
     time, and the target item may be legal only in the final set.
6. Validate active end state:
   ```
   for (inven_id, index), o in target do
     local inven, slot_name = player:getInven(inven_id), player:getInven(inven_id).name
     if inven.worn and o and inven_id ~= player.INVEN_PSIONIC_FOCUS
        and (not player:canWearObject(o, slot_name)
             or o:check("on_canwear", player, inven)) then
       -- not actually equippable even in the final set
       takeoffObject(inven_id, index); addObject(INVEN_INVEN, o)
       log "X does not fit your stats"
     end
   end
   ```
   Validate MAINHAND/OFFHAND as a pair. If a target two-hander conflicts with a target
   offhand, keep the higher-scoring side and drop the other rather than depending on loop
   order. Cleanup removals caused by our own invalid target are free (no energy).
7. Storage fill: for each QS target object not already in its target slot, remove it from
   wherever it is (if worn and not in the active target, take it off first) and
   `addObject(inven_id, o, nil, index)`. No requirement check, no `onWear`; energy is the
   quick-switch billing rule in §7.
   Objects not present in `target` and currently in a QS slot were already moved to the
   main inventory in step 2, so QS ends exactly as specified.
8. If target has no entry for a worn slot/index, leave it empty.
9. Fixups (§4 side effects) once: `actorCheckSustains(true)`,
   `breakReloading()`, `breakStepUp()`, `breakLightningSpeed()`,
   `checkTwoHandedPenalty()`, `sortInven()`, `self.changed = true`.
   (`Actor:onWear`/`onTakeoff` already trigger some of these per item; the final pass is
   still needed to settle the final set.)
10. Apply billable energy only after a successful swap (see §7). Billing is computed from
    the manual-equivalent action plan: pure active↔QS swap = one quick switch; otherwise
    takeoffs + one quick-switch action if any QS slot changed. If the swap aborted and
    rolled back, charge nothing.

Why step 5 is legitimate: with the full target set equipped, `getStat` yields the final
stats; if every target item passes `canWearObject` and does not refuse `on_canwear` at
that point, the loadout is legal and identical to what the player could have built by hand
in some order. If no legal order exists but the end state is legal, forcing is the only way
and produces the correct state. If the end state is **not** legal, we must not force — drop
the offender. PSIONIC_FOCUS items are the documented exception: Telekinetic Grasp
intentionally ignores normal wear restrictions.

Rollback: on any abort, run the same `swap` toward `original` with `force=false`,
`allow_force=false`, `charge=false`, and log a failure. Never leave a half-worn state
silently. If rollback itself fails, log a loud bug message with the current loadout.

Ordering hint (cheap, reduces force cases): equip in descending order of "stat required
minus stat granted", or simply run the fixpoint twice — first pass equips unconstrained
items, which usually unlocks the rest.

Do **not** call `doWear`/`doTakeoff`: they force `replace=true`, auto-switch tinkers, log
per item, re-sort per item, and charge energy at points we do not control. Call
`wearObject`/`takeoffObject`/`addObject` directly and replicate the needed guards, energy,
fixups, and sound suppression.

### 5.4 Revert

`revert` is just `swap(snapshot)`. Empty slots/indexes in the snapshot mean "take it off"
(or leave empty), including QS slots. Validate snapshot objects first; drop missing ones
with one log line and continue with the rest. Revert restores QS contents as well as worn
slots, so items pulled out of weapon set 2 go back to the correct QS inventory/index.
Restore `player.off_weapon_slots = snapshot.weapon_set` after a successful Revert so the
displayed Main/Off set matches. If Revert changes QS contents, it also costs the
quick-switch action from §7. Do not re-enable sustains automatically in v1 (log a hint
instead); see §9.

### 5.4.1 One-click stat UI + snapshot stack (implemented)

The dialog was replaced with six stat buttons (`STR`, `DEX`, `CON`, `MAG`,
`WIL`, `CUN`; LCK omitted) showing `current -> estimated total`, where the
estimate is `base stat - current gear bonus + target gear bonus` from
`Actions.stat_estimates`. `Actions.select_stat` reuses the baseline snapshot
when the current worn/QS loadout fingerprint (`Loadout.fingerprint`) matches the
last generated result, or when it matches the top snapshot; otherwise it pushes
a new manual-outfit snapshot onto a 3-entry stack (`state.history`, newest
first). `Revert`/`Latest` restore index 1; `Older`/`Oldest` restore indices 2/3
and move the restored entry to the top. Revert/restore clears active-result
tracking. Saved-loadout Apply also clears it.

### 5.5 Saved loadouts

Store named snapshots in `player.gearmaxxing.loadouts[name]` using the same
`(inven_id, index) → obj` shape (worn + QS). Implemented in P7 via
`Actions.save_loadout`, `Actions.apply_loadout`, `Actions.rename_loadout`,
`Actions.delete_loadout`, and `Actions.loadouts`. Dialog UI:

- dropdown listing saved loadouts with item counts, plus a name textbox;
- Save Current / Apply / Rename / Delete buttons, with second-click confirmation
  for overwrite and delete;
- Apply is exactly `swap(loadouts[name])` with the same validation/rollback and
  does not overwrite the temporary Snapshot;
- a saved loadout with empty slots means those slots are emptied on apply;
- missing items are dropped with a log line, same as Revert;
- names are trimmed, non-empty, max 40 chars, no control characters.

### 5.6 Future: generic metrics

`metric.lua` should expose a small provider interface:

```lua
{
  id = "stat:dex",
  label = "Dexterity",
  current = function(actor) return actor:getStat(actor.STAT_DEX) end,
  -- additive contribution for greedy/coordinate-ascent scoring
  contribution = function(actor, item, proposed_loadout) ... end,
  additive = true,
}
```

v1 implements only `stat:<id>` providers for the seven stats. For non-additive metrics
(spellpower, combat damage, accuracy, saves, etc.), `additive=false` tells the selector to
use measured/coordinate-ascent scoring and possibly trial-wear. Do not implement those
metrics yet; just keep the engine and UI from hardcoding "stat" everywhere.

## 6. Edge cases and required handling

| Case | Handling |
|------|----------|
| Two-hander vs offhand/shield | pair enumeration in §5.2; verify `checkTwoHandedPenalty` after |
| Dual-wield talent missing | `canWearObject` rejects; leave offhand empty, log one line |
| Psionic Focus (`etheral`) | Include `PSIONIC_FOCUS` if the body has it. "Ethereal" is the engine's typo for `infos.etheral=true`; it only means those worn items are skipped in the `canWearObject` loop that checks *other* worn items' `slot_forbid` (`ActorInventory.lua:470`). Telekinetic Grasp accepts any carried weapon/gem regardless of requirements (`data/talents/psionic/other.lua:29,32-74`), so target selection should not filter PF candidates by `canWearObject`, and final validation should skip the PF slot. Place PF targets with `addObject`, never `wearObject`. If an item already in PF has Telekinetic Grasp's `_slot_forbid`/`on_takeoff` wrapper, `takeoffObject` runs the wrapper and restores `slot_forbid`; re-adding via `addObject` is fine because PF is ethereal. |
| `GEM` slot | only exists for classes/bodies with it in `body`; enumerate, don't hardcode; max can be >1 |
| Quiver | ammo only; `canWearObject` enforces type |
| Rings / multi-gem | key snapshot and target by `(inven_id, index)`; assign top N distinct objects |
| QS_* / weapon set 2 | `is_worn=false` storage. Include contents as candidates and snapshot them. Move with `removeObject`/`addObject`, not wear/takeoff. On Maximize, QS target keeps unused items in place and empties only slots whose item was selected for an active slot. Revert restores exact QS slot/index. Energy: one quick-switch action if QS changes (§7). |
| Inventory full on unequip | main inventory has 1000 slots (`descriptors.lua:56`), so normal play cannot fill it. Keep one cheap `canAddToInven` guard and abort safely if it somehow fails; do not build UI around it |
| `on_cantakeoff` item | abort + rollback |
| `on_canwear` refusal | drop that candidate with a log line; do not force; abort only if a snapshot item cannot be restored |
| Tinkers | leave attached; they travel with the host |
| Sets | `onWear`/`onTakeoff` apply/break automatically; do not reimplement |
| Cursed / defiling-touch specials | run automatically via `onWear`/`onTakeoff`; do not special-case |
| Antimagic / `forbid_arcane` | `canWearObject` rejects; normal path |
| `no_equipment_changes` / sleep / `no_inventory_access` | abort with vanilla-style message |
| Snapshot item gone | drop from snapshot with a log line |
| Item currently in transmog chest | `__transmo`; treat as gone |
| Player dead / in dialog | guard on `game.player` and `player.dead` |
| Same item object in two slots | impossible in practice; assert, don't crash |
| Currently worn special item | its `wielder` table is already mutated; subtract active map extras before scoring (§5.2.1) |

## 7. Fairness / balance decisions (decide explicitly, don't drift)

- **Turn cost: manual-equivalent.** The swap engine may move items directly for
  correctness; the energy bill is computed from the equivalent manual action sequence, not
  from the internal function calls. Charge exactly as the player would by doing the same
  operations with the inventory UI:
  - one `useEnergy()` per successful takeoff;
  - no energy for equipping into an empty slot (`doWear` only charges when replacing);
  - if the implementation ever replaces directly, charge one for that replacement;
  - skip energy when `quick_wear_takeoff` is active and `quick_wear_takeoff_disable` is
    not set; set `EFF_SWIFT_HANDS_CD` once in that case.
  A six-slot Maximize therefore costs six turns (six takeoffs), not twelve. A two-hander
  to dual-wield swap costs one (one takeoff). Failed/rolled-back swaps cost nothing.
- **QS access costs a quick switch, like clicking Main/Off Set.** If an operation moves
  any object across the active-slot ↔ QS boundary, or otherwise changes a QS slot, charge
  one quick-switch action (`useEnergy()`), unless `quick_weapon_swap` is active. This is
  the manual UI path: QS contents are only reachable through the weapon-set switch.
  - If the whole change is a pure weapon-set swap (target active set == current QS set and
    target QS set == current active set), that is exactly one quick switch. Do not also
    charge takeoffs for the four swapped pairs.
  - For mixed changes, charge the quick switch once, then charge normal takeoffs only for
    active slots that still differ after accounting for items moved by that switch.
  - Do not charge both a quick switch and a per-item QS move for the same object.
  QS moves still use the non-worn `removeObject`/`addObject` path internally, but the
  energy bill must reflect the manual quick-switch action.
- No `respect_cost` config option and no cheat toggle in v1. Always use the manual cost.
- Do not reuse `doWear`/`doTakeoff`, because they force replacement semantics, auto-switch
  tinkers, log per item, re-sort per item, and charge at points that do not match our
  planned sequence. Call `wearObject`/`takeoffObject`/`addObject` directly.
- No cooldown in v1; energy cost is the limiter. Consider an optional cooldown later only
  if it proves abusable.
- Never place items on the floor. Main inventory is effectively never full in normal
  gameplay; if the defensive capacity guard trips, abort before touching anything.
- Maximize may leave a slot empty when no candidate has a positive target-stat value.
  That is still `swap(target)`, not a special case.

## 8. Testing

The machine now has a real 1.7.6 binary at
`~/t-engine4-linux64-1.7.6/t-engine`, plus `xvfb-run`, `lua5.1`/`luac5.1`, and
`luajit`. The binary can boot headless under Xvfb, so use it for load/smoke tests.

**Headless boot/load smoke test:**

```sh
mkdir -p /tmp/opencode/te4-gearmaxxing-home
ln -sfn ~/code/addon-testing/tome-gearmaxxing \
  ~/t-engine4-linux64-1.7.6/game/addons/tome-gearmaxxing
cd ~/t-engine4-linux64-1.7.6
SDL_AUDIODRIVER=dummy xvfb-run -a ./t-engine \
  --home /tmp/opencode/te4-gearmaxxing-home \
  --no-steam --no-web --logtofile
```

Do **not** use `--safe-mode`: it disables addons. The main menu alone still only loads
the `boot` module, so it does not prove a `for_module = "tome"` addon loaded. To exercise
`hooks/load.lua`, keybinds, and dialog requires, start or load a ToME character (or use a
temporary `ToME:load` probe that prints and quits). Check the log for
`Checking addon tome-gearmaxxing`, Lua errors, and keybind registration. Static checks and
mock tests still cover most logic without a manual session.

**Static / unit checks (do here, cheap):**
- `luac5.1 -p` (or `lua5.1 -e "assert(loadfile(...))"`) on every Lua file. Use Lua 5.1,
  not the system Lua 5.5, because T-Engine runs 5.1 semantics.
- Grep the addon for `o.require` reads used as validation (should be none).
- Grep that every `addObject` in the swap path is intentional (bypass points commented).
- Confirm every engine API used exists at the cited line in the extracted 1.7.6 package.
- Unit-test `metric.lua`/`special.lua`/`loadout.lua` with small stubbed actors and item
  tables: candidate ranking, empty slots, two rings, GEM, set pairs, Psiblades, negative
  stat items, and the current-worn double-count regression.
- Unit-test `swap.lua` with stub `wearObject`/`takeoffObject`/`addObject` functions:
  fixpoint, force fallback, validation drop, rollback, and energy count.

**In-game checklist (batch the human-visible parts, one session):**

1. New character, cheat/console a few artifacts with stat bonuses, verify Snapshot→
   Maximize picks the max item per slot and Revert restores exactly (compare slot-by-slot,
   including two rings).
2. The Shantiz case: base dex below 30, armor with +str and +dex, dagger requires dex 30
   and gives +20 dex. Maximize must succeed (fixpoint or force) and end state must pass
   `canWearObject` for every worn item.
3. Swap from two-hander to dual daggers (+ quiver) and back.
4. Weapon set 2: stash a high-stat weapon/ring in `QS_MAINHAND`, Maximize uses it, Revert
   puts it back in `QS_MAINHAND` (not the main inventory), no other QS item moves, and the
   Main/Off set flag matches the snapshot.
5. QS energy: a pure weapon-set swap costs one quick-switch turn (or zero with
   `quick_weapon_swap`), not one turn per swapped pair and not a second takeoff for the
   item moved out of an active slot.
6. Two rings / multi-gem body: both indexes are filled, reverted, and never duplicate the
   same object.
7. Fanged Collar / cursed takeoff blocker → clean abort, loadout unchanged, no energy
   charged.
8. Sustained talents (e.g. a stat-based sustain) → confirm they drop, and that Revert does
   not resurrect them; log hint visible.
9. Save, load, Revert → works (snapshot persisted, object refs valid).
10. Sell/destroy one snapshot item, then Revert → logs and continues with the rest.
11. Tinker on a weapon across a swap → tinker still attached, not duplicated.
12. In combat, confirm the energy spent equals one turn per takeoff (six changed slots =
    six turns; two-hander to dual-wield = one), not one per item moved both ways.
13. Conditional-stat specials: test at least Vestments (Human), Guidance/Witch-Bane
    (antimagic), Crown of Command / Orc Feller (Halfling), and a Psiblades mindstar.
14. Set bonus: Kroltar helm + scale mail gives +14 luck in the Maximize ranking; Eternal
    Night crown + bindings gives +10 cunning.

Console smoke test the user can paste:

```lua
local p = game.player
for id, inv in pairs(p.inven) do
  if inv.worn then
    for i, o in ipairs(inv) do
      print(id, i, o.name, p:canWearObject(o, inv.name))
    end
  end
end
```

Energy check:

```lua
local p = game.player
print("energy before", p.energy.value)
-- run Maximize
print("energy after", p.energy.value)
```

## 9. Decisions locked (from user)

1. **Turn cost**: manual-equivalent. No free swap, no `respect_cost` option. One
   `useEnergy()` per takeoff; equipping into an empty slot is free, matching vanilla
   `doTakeoff`/`doWear`. A QS change costs one quick-switch action, as if clicking
   Main/Off Set; see §7.
2. **Sustains**: do not auto-re-enable after Maximize/Revert. Log a hint only. Most users
   have their own sustain setup.
3. **PSIONIC_FOCUS / GEM**: include them when present. "Ethereal" is not a reason to skip
   the PF slot; it only changes the `slot_forbid` scan (`ActorInventory.lua:470`).
   Telekinetic Grasp accepts any carried weapon/gem regardless of requirements, so PF
   candidates are not filtered by `canWearObject`, PF items go in with `addObject` (not
   `wearObject`), and final validation skips the PF slot. If Telekinetic Grasp's
   `_slot_forbid`/`on_takeoff` wrapper is present, `takeoffObject` restores it.
4. **QS / weapon set 2**: include `QS_*` contents as candidate sources and in snapshots,
   restore each item to its exact QS slot/index on Revert, and restore
   `player.off_weapon_slots`. QS items are storage, not worn; move them with
   `removeObject`/`addObject`. Requirements on QS-sourced items are juggled by the same
   fixpoint/force logic as any other target item. Energy follows the quick-switch rule in
   §7.
5. **Special stats**: target 1.7.6 with a small map of conditional item/set stat sources
   (§5.2.1). Use raw `wielder.inc_stats` for everything else. Keep an optional
   trial-wear/measurement fallback for unknown post-1.7.6 cases, not as the v1 default.
6. **Metric scope**: v1 maximizes a stat only. Design the metric/provider layer so
   spellpower, physical power, combat damage, accuracy, saves, etc. can be added later
   without changing the swap engine. Do not implement them now.
7. **Keybind**: `Ctrl+Shift+G`, encoded as `'sym:_g:true:true:false:false'`.
8. **Saved loadouts**: stored as named snapshots; UI implemented in P7. Apply uses the
   same swap engine.

## 10. Non-goals

- No auto-equip on level-up, no AI use, no enemy/pet gear management.
- No respec of stat points, no talent point handling.
- No changes to requirement rules (e.g. making gear usable without reqs).
- No gear-score optimization for damage/resists in v1; stat metric only.
- No saved-loadout UI beyond the implemented P7 dialog (list/save/apply/rename/delete).
- No default trial-wear measurement in v1; 1.7.6 conditional map plus static fields.
