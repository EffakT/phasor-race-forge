# Phasor Race Track Modules

A collection of reusable Phasor Lua modules for building custom Halo Race tracks.

The modules let you change things like checkpoints, player spawns, and vehicle positions at runtime, using Lua configuration instead of editing the map in Sapien, Guerilla, or a gametype editor.

The important part is that these aren't just changing things Phasor already exposes. They read and modify the game's existing scenario data in memory, allowing us to work around limits that are normally fixed by the map or gametype.

## The goal

Normally, a Race map has whatever checkpoints, spawn points, and vehicles its author placed in the map.

If a map has five checkpoints, you get five checkpoints. If the map doesn't have enough suitable spawn points, you can't simply add more through the normal tools.

This library is intended to remove some of those restrictions.

For example, a track script can define thirty-two checkpoint locations and have the server configure the Race data to use them, even if the original map only contained five Race checkpoints.

The same approach can be used for other parts of the scenario data, such as player spawns, placed vehicles, teleporters, and launch pads.

Everything is configured through Lua and applied to the running server. There is no need to recompile the map, open it in Sapien, or modify the `.map` file.

## How it works

Each module deals with a specific piece of the scenario's runtime memory.

The required offsets and structure fields have been worked out using a combination of:

* Ghidra decompilation of the dedicated server binary
* Invader's published HEK tag definitions
* Calculating forward from known, Ghidra-confirmed structures
* Cross-checking the resulting addresses against the running game

This project targets the retail PC dedicated server (`haloded.exe`). Community CE offset lists are useful for structure layout, but their absolute addresses must not be copied without checking the module header.

The modules are deliberately documented in detail. The file header for each module explains the relevant structure layout, where the offsets came from, what has been confirmed in Ghidra, and what has actually been tested on a live server.

If an offset or behaviour isn't fully understood, it is called out rather than treated as fact.

## Data edits, not code patches

A deliberate goal of this project is to modify **data that the engine has already allocated**, rather than patching the engine itself.

For example, the checkpoint module can repurpose existing netgame flags and change the data the Race gametype uses. It doesn't allocate a larger checkpoint array or inject new executable code.

Likewise, the player spawn module works with the spawn-point capacity already present in the scenario.

This makes the changes considerably easier to reason about and reverse.

There are cases where a desired feature may not be possible through data changes alone. Race's proximity-based vehicle selection is one example still being investigated. If that ultimately requires modifying native game logic, it is treated as a separate and significantly riskier problem rather than something the modules will quietly patch around.

## Modules

| Module                       | Description                                                                                                                          |
| ---------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| `race-checkpoints.lua`       | Moves Race checkpoints to custom coordinates and can add or remove checkpoints by promoting or demoting netgame flags.               |
| `announcements.lua`          | Generic chat announcements for events such as player joins, round starts, and timed messages.                                        |
| `checkpoint-progress.lua`    | Tells players which checkpoint they need to reach next, including wrapping back to the first checkpoint after completing a lap.      |
| `player-spawns.lua`          | Changes Race-applicable player spawn locations, including team-specific spawns and `override`/`append` modes.                        |
| `vehicle-spawns.lua`         | Moves placed vehicle objects by changing their position and orientation. Type and quantity control lives in `gametype-vehicles.lua`. |
| `gametype-vehicles.lua`      | Sets per-type vehicle counts on the loaded gametype variant.                                                                         |
| `gametype-race.lua`          | Writes Race rules onto the loaded variant: race type, lap limit, team scoring, timers, weapons, shields, HUD indicator, lives.       |
| `dynamic-race-laps.lua`      | Sets the live server lap cap from player-count bands. Does not push the networked HUD copy; chat/whisper is the client signal.       |
| `custom-vehicle-spawns.lua`  | Creates vehicle pads with `createobject` when a map has no native vehicle placements, or not enough of them.                         |
| `vehicle-portals.lua`        | Moves a whole vehicle through a portal sphere. Native Race teleporters leave the vehicle behind.                                     |
| `vehicle-flingers.lua`       | Launch pads: an occupied vehicle in a trigger sphere gets a boost, with optional teleport-then-launch and spin.                      |
| `object-table.lua`           | Watches Halo's shared 2048-slot object table and warns when occupancy is near the cap.                                               |
| `track-host.lua`             | Fans one script's Phasor callbacks out to several module instances so tracks do not write hook bodies.                               |
| `fall-damage-toggle.lua`     | Blocks fall/distance damage except below a configurable deathplane Z, so an off-map fall can still kill.                             |

Checkpoint carets, portal markers, and flinger rings are on by default. They are track visuals, not a debug mode. Pickup is blocked through `OnObjectInteraction`.

They occupy the same 2048-slot object table as bipeds, vehicles, weapons, and projectiles. A join can fail silently when that table is full. Type `objects` in the server console to read the live count.

## Using the modules

The modules are intended to be used from a per-track script.

Each module is independent and doesn't require the others. A track can load whichever modules it needs, configure them with the track's data, then `host:add` each instance and `host:bind()`. TrackHost writes the Phasor globals. `GetRequiredVersion` stays in the track file.

For example:

```lua
local RaceCheckpoints = dofile(
    getprofilepath() .. "scripts\\modules\\race-checkpoints.lua"
)
local TrackHost = dofile(
    getprofilepath() .. "scripts\\modules\\track-host.lua"
)

local track = RaceCheckpoints.new({
    nav_points = {
        {name = "First checkpoint", x = 0, y = 0, z = 0},
        -- ...
    },
})

local host = TrackHost.new()
host:add(track)
host:bind()

function GetRequiredVersion()
    return 200
end
```

Add order is dispatch order. Missing methods are skipped, so you do not have to wire every hook by hand. See `ba-track-1.lua` for the full add list.

The complete working example is `ba-track-1.lua` (BoardingAction, track design by HR Bugz). It combines checkpoints, spawns, custom vehicles, portals, launch pads, progress messages, Race variant settings, dynamic lap bands, fall-damage toggle, and the object-table monitor.

If a track uses both `gametype-race.lua` and `dynamic-race-laps.lua`, omit `score_limit` on `gametype-race` so the lap-band module owns that field.

`bg-track-1.lua` is a thinner Blood Gulch example using the same modules without custom vehicles, portals, or flingers.

## Status

This is an active project and the modules are being added as more parts of Halo's Race-related data are understood.

`race-checkpoints.lua`, `announcements.lua`, `checkpoint-progress.lua`, `player-spawns.lua`, `gametype-vehicles.lua`, `gametype-race.lua`, `dynamic-race-laps.lua`, `custom-vehicle-spawns.lua`, `vehicle-portals.lua`, `vehicle-flingers.lua`, `object-table.lua`, `track-host.lua`, and `fall-damage-toggle.lua` are working.

`vehicle-spawns.lua` currently handles relocating placed vehicles. Type and quantity control is handled separately by `gametype-vehicles.lua`. Race's proximity / spawn-all-at-once behaviour is still open.

See `scripts/modules/wip/VEHICLE_SPAWNS_PLAN.md` for the current findings and where that investigation can be continued.

See `docs/MAX-RACE-CHECKPOINTS.md` for why Race hard-caps at 32 checkpoints.
