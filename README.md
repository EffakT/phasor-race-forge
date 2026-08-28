# Phasor Race Track Modules

A collection of reusable Phasor Lua modules for building custom Halo CE Race tracks.

The modules let you change things like checkpoints, player spawns, and vehicle positions at runtime, using Lua configuration instead of editing the map in Sapien, Guerilla, or a gametype editor.

The important part is that these aren't just changing things Phasor already exposes. They read and modify the game's existing scenario data in memory, allowing us to work around limits that are normally fixed by the map or gametype.

## The goal

Normally, a Race map has whatever checkpoints, spawn points, and vehicles its author placed in the map.

If a map has five checkpoints, you get five checkpoints. If the map doesn't have enough suitable spawn points, you can't simply add more through the normal tools.

This library is intended to remove some of those restrictions.

For example, a track script can define nine checkpoint locations and have the server configure the Race data to use them, even if the original map only contained five Race checkpoints.

The same approach can be used for other parts of the scenario data, such as player spawns and placed vehicles.

Everything is configured through Lua and applied to the running server. There is no need to recompile the map, open it in Sapien, or modify the `.map` file.

## How it works

Each module deals with a specific piece of the scenario's runtime memory.

The required offsets and structure fields have been worked out using a combination of:

* Ghidra decompilation of the dedicated server binary
* Invader's published HEK tag definitions
* Calculating forward from known, Ghidra-confirmed structures
* Cross-checking the resulting addresses against the running game

The modules are deliberately documented in detail. The file header for each module explains the relevant structure layout, where the offsets came from, what has been confirmed in Ghidra, and what has actually been tested on a live server.

If an offset or behaviour isn't fully understood, it is called out rather than treated as fact.

## Data edits, not code patches

A deliberate goal of this project is to modify **data that the engine has already allocated**, rather than patching the engine itself.

For example, the checkpoint module can repurpose existing netgame flags and change the data the Race gametype uses. It doesn't allocate a larger checkpoint array or inject new executable code.

Likewise, the player spawn module works with the spawn-point capacity already present in the scenario.

This makes the changes considerably easier to reason about and reverse.

There are cases where a desired feature may not be possible through data changes alone. Vehicle type and quantity control is one example currently being investigated. If that ultimately requires modifying native game logic, it is treated as a separate and significantly riskier problem rather than something the modules will quietly patch around.

## Modules

| Module                    | Description                                                                                                                             |
| ------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| `race-checkpoints.lua`    | Moves Race checkpoints to custom coordinates and can add or remove checkpoints by promoting or demoting netgame flags.                  |
| `announcements.lua`       | Generic chat announcements for events such as player joins, round starts, and timed messages.                                           |
| `checkpoint-progress.lua` | Tells players which checkpoint they need to reach next, including wrapping back to the first checkpoint after completing a lap.         |
| `player-spawns.lua`       | Changes Race-applicable player spawn locations, including team-specific spawns and `override`/`append` modes.                           |
| `vehicle-spawns.lua`      | Moves placed vehicle objects by changing their position and orientation. Vehicle type and quantity control is still being investigated. |

## Using the modules

The modules are intended to be used from a per-track script.

Each module is independent and doesn't require the others. A track can load whichever modules it needs, configure them with the track's data, and then forward the relevant Phasor lifecycle callbacks to them.

For example:

```lua
local RaceCheckpoints = dofile(
    getprofilepath() .. "scripts\\modules\\race-checkpoints.lua"
)

local track = RaceCheckpoints.new({
    nav_points = {
        {name = "First checkpoint", x = 0, y = 0, z = 0},
        -- ...
    },
})

function GetRequiredVersion()
    return 200
end

function OnNewGame(map)
    track:on_new_game(map)
end
```

A more complete example is included in `bg-track-1.lua`, which combines four of the modules into a single working track script.

## Status

This is an active project and the modules are being added as more parts of Halo's Race-related data are understood.

`race-checkpoints.lua`, `announcements.lua`, `checkpoint-progress.lua`, and `player-spawns.lua` are working.

`vehicle-spawns.lua` currently handles relocating placed vehicles, but work on vehicle type and quantity control is paused. The remaining question is whether Race's vehicle selection can be changed through the existing runtime data, or whether changing it would require patching native game logic.

See `VEHICLE-SPAWNS-PLAN.md` for the current findings and where that investigation can be continued.
