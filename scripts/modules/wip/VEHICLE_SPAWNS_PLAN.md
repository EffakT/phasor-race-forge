# Vehicle spawn control — plan

Roadmap for turning `vehicle-spawns.lua` into a fully Lua-configurable,
per-map vehicle director: choose which vehicle types can spawn, how many,
where they spawn, and eventually whether Race spawns all of them or only
the closest one to each player.

Currently paused/disabled while other track work continues. This document
is the current state to pick back up from.

## Vision

The goal is to give track builders the same freedom a map or gametype
modder normally has when configuring vehicles, without being restricted by
what the map already happens to contain.

That means being able to choose:

- which vehicle types are used
- how many of each can spawn
- where they spawn
- which team they belong to
- eventually, how Race decides which vehicles to spawn

The approach is the same as the other systems in this project: use Lua's
runtime memory access to modify data the stock tools normally treat as
fixed.

## The three goals

### 1. Type control

**Achievable now.**

A vehicle placement's `type` field (`+0x00`) is a vehicle palette index.
Changing it changes which vehicle is created by that placement.

This means an existing placement can be repurposed from one vehicle type
to another.

For example, an unused Ghost placement could become another Warthog.

There is one remaining limitation: the active gametype variant has its own
vehicle allowlist. A vehicle type that is disabled there cannot be made
available by changing the scenario placement alone.

The next step is therefore to find where the loaded gametype's vehicle
allowlist lives in memory so this can eventually be controlled from Lua as
well.

### 2. More vehicles than the map normally provides

**Achievable now.**

The scenario already has a fixed number of vehicle placements. Rather than
adding new entries, existing placements can be repurposed by changing
their `type`.

For example, if a map has:

- 3 Warthogs
- 3 Rocket Warthogs
- 4 Ghosts

then some of those placements can be changed to Warthogs, giving more
Warthogs without changing the size of the vehicle array.

The hard limit is therefore the map's total number of vehicle placements,
not the number originally allocated to a particular vehicle type.

### 3. Spawn all vehicles instead of only the closest one

**Still unknown.**

Race currently selects vehicles based on proximity to the player's spawn
point.

The important question is whether that behaviour comes from data or
native Race logic.

There are two possibilities:

- **Data setting:** there is some setting in the loaded gametype data that
  controls vehicle spawning behaviour.
- **Native logic:** Race contains hardcoded logic that selects the closest
  vehicle placement.

The data possibility should be investigated first.

If it turns out to be native logic, changing it would require finding and
patching the relevant engine code. That is a substantially different and
riskier approach than the tag-data modifications used elsewhere in this
project.

## What we know

- `vehicle-spawns.lua` relocates existing `ScenarioVehicle` placements.
- The vehicle reflexive starts at `0x240`.
- Each `ScenarioVehicle` is `0x78` bytes.
- Position and rotation changes have been confirmed working in-game.
- The changes are made directly to the scenario data and do not require a
  map reset.
- `multiplayer_spawn_flags` were already permissive on the tested map.
- Changing those flags did not solve the Race spawning issue.
- The active gametype's vehicle allowlist is the actual gate preventing
  disabled vehicle types from spawning.
- Race then applies its own proximity-based vehicle selection.
- The proximity is based on the player's spawn point, not their current
  position.
- Vehicle tag names can be resolved through the palette entry's tag ID and
  the global tag table.

## Bloodgulch reference

The current test map has 28 vehicle placements:

| Palette index | Vehicle | Count |
|---|---|---:|
| 0 | `vehicles\warthog\mp_warthog` | 6 |
| 1 | `vehicles\scorpion\scorpion_mp` | 6 |
| 2 | `vehicles\ghost\ghost_mp` | 8 |
| 3 | `vehicles\rwarthog\rwarthog` | 6 |
| 4 | `vehicles\banshee\banshee_mp` | 2 |

The placements are split evenly between red and blue.

The currently loaded gametype only allows the normal Warthog.

## Why the gametype allowlist matters

Changing the scenario placement's `type` only changes what that placement
is capable of creating.

It does not bypass the gametype's vehicle restrictions.

So the eventual system needs two separate pieces:

1. Change the scenario placements to the vehicle types configured by Lua.
2. Change the active gametype data so those vehicle types are actually
   allowed.

The first part is already understood.

The second part is the next investigation.

## Why not patch Race yet?

Everything built so far modifies existing data structures:

- checkpoint data
- player spawn data
- vehicle placement data

These changes are relatively contained. If a value is wrong, the usual
result is a misplaced object or an otherwise incorrect configuration.

Changing native Race logic is different.

It would require:

- finding the vehicle-selection function in Ghidra
- identifying the proximity-selection branch
- determining whether it is actually Race-specific
- finding a safe way to alter that behaviour
- testing the patch against the running server

A bad code patch could crash the server or corrupt game state rather than
simply producing an incorrect spawn.

There is also no live debugger available for safely stepping through the
running server, so this should only be attempted once the data-based
possibility has been ruled out.

## Recommended order

### 1. Find the loaded gametype vehicle settings

Investigate where the active gametype's vehicle allowlist is stored in
memory.

Start with the available game-variant definitions and determine whether
the relevant structure can be identified from the loaded `HRLRace1`
variant.

If necessary, use the same memory-scanning/diff approach used during the
earlier reverse-engineering work.

This should also tell us whether the vehicle spawning behaviour itself is
controlled by the same data.

### 2. Add vehicle type control

Add a `vehicle_type` option to `vehicle-spawns.lua`.

For example:

```lua
red = {
    {x = 100.5, y = -174.0, z = 0.74, yaw = 0, vehicle_type = "warthog"},
    {x = 110.0, y = -180.0, z = 0.74, yaw = 1.57, vehicle_type = "ghost"},
}
```

The module should resolve the configured vehicle name to its palette index
and write that value to the placement's `type` field.

Placements that are not claimed by configuration should remain unchanged.

### 3. Add quantity control

Once type control works, repurposing existing placements naturally gives
control over quantity.

For example, a map with 28 placements could theoretically be configured
as 20 Warthogs, 4 Ghosts and 4 Banshees, assuming the gametype allows all
three types.

There is no need to grow the scenario's vehicle array.

### 4. Investigate Race's vehicle selection

Only after the gametype data has been understood should we determine
whether the "closest vehicle only" behaviour is configurable.

If it is data-driven, expose it through the module.

If it is hardcoded, then and only then investigate the relevant native
function and whether patching it is worthwhile.

### 5. Re-enable the track configuration

Once the vehicle director has something useful to configure, re-enable the
vehicle module in the track script and start testing actual track layouts.