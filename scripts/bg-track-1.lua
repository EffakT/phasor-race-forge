--[[
    bg-track-1.lua - Blood Gulch Race track #1

    Entry-point script for this track. The track configuration lives
    here, while the actual memory manipulation is handled by the
    individual modules.

    This currently uses:

      - race-checkpoints.lua
      - announcements.lua
      - checkpoint-progress.lua
      - player-spawns.lua
      - object-table.lua
      - track-host.lua

    Each module is independent, so this script only needs to configure
    them and host:add each instance. TrackHost writes the Phasor
    globals. See the individual module headers for how each one works.

    vehicle-spawns.lua is currently disabled. Relocating placements
    works, but this track does not yet have a vehicle layout to apply.
    Type and quantity control lives in gametype-vehicles.lua.

    See ba-track-1.lua for the complete BoardingAction example, which
    also uses custom vehicles, portals, and launch pads.
]]

local RaceCheckpoints = dofile(getprofilepath() .. "scripts\\modules\\race-checkpoints.lua")
local Announcements = dofile(getprofilepath() .. "scripts\\modules\\announcements.lua")
local CheckpointProgress = dofile(getprofilepath() .. "scripts\\modules\\checkpoint-progress.lua")
local PlayerSpawns = dofile(getprofilepath() .. "scripts\\modules\\player-spawns.lua")
local ObjectTable = dofile(getprofilepath() .. "scripts\\modules\\object-table.lua")
local TrackHost = dofile(getprofilepath() .. "scripts\\modules\\track-host.lua")
-- local VehicleSpawns = dofile(getprofilepath() .. "scripts\\modules\\vehicle-spawns.lua")

local nav_points = {
    {name = "Red base back entrance",       x = 95.49,   y = -165.11,  z = 0.13},
    {name = "Red base front entrance",      x = 95.67,   y = -153.75,  z = 0.13},
    {name = "Blue base front entrance",     x = 40.36,   y = -85.09,   z = 0.13},
    {name = "Midfield below red cliff",     x = 67.122,  y = -149.864, z = 0.972},
    {name = "Red base right side entrance", x = 101.020, y = -159.543, z = 0.142},
    {name = "Front of Red Base hill",       x = 79.893,  y = -141.574, z = 2.462},
    {name = "Behind Blue Base to the Left", x = 17.457,  y = -57.678,  z = 6.298},
    {name = "Just below sniper crest",      x = 27.921,  y = -112.403, z = 6.172},
    {name = "Red base right back corner",   x = 57.955,  y = -182.155, z = 8.176},
}

local track = RaceCheckpoints.new({
    nav_points = nav_points,

    -- Enable the "navs"/"navs N" chat command. This is useful for
    -- checking the configured checkpoint names in-game.
    navs_chat_command = "navs",

    -- The remaining options use the defaults from race-checkpoints.lua.
    -- These are the settings already tested on this map:
    --   promote_spare_flags = true
    --   demote_excess_real_flags = true
    --   safe_spare_flag_types = {0, 1, 2, 8}
    --
    -- Types 4, 6 and 7 are deliberately excluded. See the module header
    -- for the reason each spare flag type is considered safe or unsafe.
})

local announcer = Announcements.new({
    messages = {
        {
            text = "This map uses custom checkpoints - see health packs on ground for nav points.",
            on_join = true, on_game_start = true, on_interval = false,
        },
        {
            text = "Type 'navs' in chat to list the checkpoint/nav point names.",
            on_join = true, on_game_start = true, on_interval = false,
        },
        {
            text = "Type 'nav' in chat to see your next checkpoint.",
            on_join = true, on_game_start = true, on_interval = false,
        },
        {
            text = "Are you lost? Type 'nav' to see where to go next.",
            on_join = false, on_game_start = false, on_interval = true,
        },
    },
})

local progress = CheckpointProgress.new({
    -- Same nav_points table as the track. The module resolves names,
    -- marker-center positions, and the optional next-checkpoint drops.
    nav_points = nav_points,
    race_track = track,
    next_chat_command = "nav",
})

local object_table = ObjectTable.new({})

local player_spawns = PlayerSpawns.new({
    -- Position taken from show_pos in-game.
    --
    -- facing is stored in radians. Reading it back in-game gives a small
    -- difference of roughly 0.3-0.5 degrees, but this has no noticeable
    -- gameplay effect. See the KNOWN ISSUE section in player-spawns.lua.
    red = {
        {x = 104.98, y = -162.94, z = 0.49, facing = 2.9825},
    },
})

-- Vehicle spawning is disabled until this track has a layout to apply.
-- Uncomment this and the dofile above to continue that work.
-- local vehicle_spawns = VehicleSpawns.new({
--     red = {},
--     blue = {},
--     debug_log = true,
-- })

-- player_spawns is configured but not added -- applying that layout is
-- still commented out. vehicle_spawns is disabled the same way.
local host = TrackHost.new()
host:add(track)
host:add(announcer)
host:add(progress)
host:add(object_table)
host:bind()

---@return number Required API version (200).
function GetRequiredVersion()
    return 200
end
