# Vehicle spawn control

Roadmap for Lua-configurable Race vehicles: type, quantity, placement, and eventually whether Race spawns all of them or only the closest one to each player.

Type and quantity are now handled by `gametype-vehicles.lua`. Placement relocation remains in `vehicle-spawns.lua`. Maps with no native vehicle placements use `custom-vehicle-spawns.lua`.

The remaining open question is Race's proximity-based selection (goal 3 below).

## Current split

These are three different mechanisms, not one unfinished module.

### `gametype-vehicles.lua` — type and quantity

Race does not read a scenario placement's stored `type` field when deciding what to spawn.

It treats the map's vehicle placements as a shared pool of positions, then stamps whatever type and count the loaded game variant asks for.

The loaded variant's per-team count dwords live at:

* base `0x671340` (retail PC `haloded.exe`)
* red `+0x60`
* blue `+0x64`

Each dword contains packed 3-bit counts (0-7) for warthog, ghost, tank, rocket warthog, banshee, and turret. Bits 0-3 are unknown and are left untouched.

This has been live-tested: writing those dwords from Lua changes what actually spawns on the next round, with no variant file edit.

### `vehicle-spawns.lua` — relocation only

Moving a placement's position and orientation still works. Changing its `type` field does not change what Race instantiates.

If a map already has vehicle placements, this module can relocate them. Type and quantity still have to be set through `gametype-vehicles.lua`.

### `custom-vehicle-spawns.lua` — maps with no placements

BoardingAction's vehicles reflexive is empty. There is nothing for the two modules above to act on.

That track creates vehicle pads with `createobject` instead. Those objects sit outside Race's native spawn logic, so `gametype-vehicles.lua` should be set to all zeros on the same track to avoid confusion.

## The three original goals

### 1. Type control

Done, via the loaded gametype variant (`gametype-vehicles.lua`).

Changing a scenario placement's `type` field is not sufficient. The variant allowlist/count table is the real gate.

### 2. More vehicles than the map originally assigned to one type

Done for maps that already have placements: Race will use unused placements as extra slots up to the map's total placement count, according to the variant counts.

Maps with zero placements cannot be expanded this way without growing scenario arrays. `custom-vehicle-spawns.lua` is the current workaround, with the shared 2048-slot object table as the practical limit.

### 3. Spawn all vehicles instead of only the closest one

Still open.

The variant count is a ceiling, not a "spawn N immediately" target. Vehicles still appear progressively as players join, based on proximity to the player's spawn point.

Two possibilities remain:

* There is some other data setting that controls this behaviour.
* Race contains hardcoded logic that selects the closest placement.

The data possibility should be exhausted first. Patching native Race logic is a different and significantly riskier category of change than the data edits used elsewhere in this project.

## What we know

* `vehicle-spawns.lua` relocates existing `ScenarioVehicle` placements.
* The vehicles reflexive starts at `0x240`.
* Each `ScenarioVehicle` is `0x78` bytes.
* Position and rotation changes have been confirmed in-game and do not require a map reset.
* There is no Race-specific bit in `multiplayer_spawn_flags`.
* The loaded gametype's per-type count table is the actual type/quantity control.
* Race then applies its own proximity-based vehicle selection, based on the player's spawn point rather than their current position.
* `GAMETYPE_BASE` `0x671340` is retail PC. Community CE lists often use `0x5F5498` for the same conceptual struct; that address is not used here.

## Blood Gulch reference

The Blood Gulch test map has 28 vehicle placements:

| Palette index | Vehicle | Count |
|---|---|---:|
| 0 | `vehicles\warthog\mp_warthog` | 6 |
| 1 | `vehicles\scorpion\scorpion_mp` | 6 |
| 2 | `vehicles\ghost\ghost_mp` | 8 |
| 3 | `vehicles\rwarthog\rwarthog` | 6 |
| 4 | `vehicles\banshee\banshee_mp` | 2 |

The currently loaded Race variant originally only allowed the normal Warthog. That restriction is now controllable from Lua.

## Why not patch Race yet?

Everything built so far modifies existing data structures:

* checkpoint data
* player spawn data
* vehicle placement data
* loaded gametype variant counts

These changes are relatively contained. If a value is wrong, the usual result is a misplaced object or an otherwise incorrect configuration.

Changing native Race logic is different. It would require finding the vehicle-selection function, identifying the proximity-selection branch, determining whether it is actually Race-specific, and testing a patch against the running server.

A bad code patch could crash the server or corrupt game state rather than simply producing an incorrect spawn.

## Recommended order

1. Keep using `gametype-vehicles.lua` for type and quantity, and `vehicle-spawns.lua` or `custom-vehicle-spawns.lua` for positions, depending on whether the map has native placements.
2. Investigate whether Race's closest-only behaviour is configurable in the loaded variant or elsewhere in data.
3. Only if that is hardcoded, decide whether patching the native function is worthwhile.
4. Re-enable `vehicle-spawns.lua` in `bg-track-1.lua` once that track has an actual vehicle layout to configure.
