--[[
    bg-track-1.lua - Blood Gulch Race track #1

    Entry-point script for this track. The track configuration lives here,
    while the actual memory manipulation is handled by the individual
    modules.

    This currently uses four modules:
      - race-checkpoints.lua
      - announcements.lua
      - checkpoint-progress.lua
      - player-spawns.lua

    Each module is independent, so this script only needs to configure
    them and forward the Phasor callbacks they use. See the individual
    module headers for how each one works.

    vehicle-spawns.lua is currently disabled.

    Investigation found that Race checks the active gametype variant's
    vehicle allowlist before doing its proximity-based vehicle selection.
    This allowlist is part of the saved game variant, not the scenario
    tag. The HRLRace1 variant currently only allows Warthogs.

    This means moving a placement for a disabled vehicle type does not
    make that vehicle spawn. The placement still exists, but Race will
    reject its type before the proximity selection happens.

    There are two possible ways to continue this:
      1. Enable the required vehicle types in the gametype variant.
      2. Change the placement `type` field so existing placements can be
         repurposed as Warthog spawns.

    The second option would be useful here because Blood Gulch only has
    six native Warthog placements near the player spawns.

    This script is the successor to the original single-file
    custom-race-cp.lua. The checkpoint positions and settings below are
    the same ones that were already tested on this map; they have just
    been moved into the reusable modules.
]]

local RaceCheckpoints = dofile(getprofilepath() .. "scripts\\modules\\race-checkpoints.lua")
local Announcements = dofile(getprofilepath() .. "scripts\\modules\\announcements.lua")
local CheckpointProgress = dofile(getprofilepath() .. "scripts\\modules\\checkpoint-progress.lua")
local PlayerSpawns = dofile(getprofilepath() .. "scripts\\modules\\player-spawns.lua")
-- local VehicleSpawns = dofile(getprofilepath() .. "scripts\\modules\\vehicle-spawns.lua") -- disabled, see module header

local track = RaceCheckpoints.new({
    nav_points = {
        {name = "Red base back entrance",       x = 95.49,   y = -165.11,  z = 0.13},
        {name = "Red base front entrance",      x = 95.67,   y = -153.75,  z = 0.13},
        {name = "Blue base front entrance",     x = 40.36,   y = -85.09,   z = 0.13},
        {name = "Midfield below red cliff",     x = 67.122,  y = -149.864, z = 0.972},
        {name = "Red base right side entrance", x = 101.020, y = -159.543, z = 0.142},
        {name = "Front of Red Base hill",       x = 79.893,  y = -141.574, z = 2.462},
        {name = "Behind Blue Base to the Left", x = 17.457,  y = -57.678,  z = 6.298},
        {name = "Just below sniper crest",      x = 27.921,  y = -112.403, z = 6.172},
        {name = "Red base right back corner",   x = 57.955,  y = -182.155, z = 8.176},
    },

    -- Enable the "navs"/"navs N" chat command. This is useful for checking
    -- the configured checkpoint names in-game.
    navs_chat_command = "navs",

    -- The remaining options use the defaults from race-checkpoints.lua.
    -- These are the settings already tested on this map:
    --   promote_spare_flags = true
    --   demote_excess_real_flags = true
    --   safe_spare_flag_types = {0, 1, 2, 8}
    --
    -- Types 4, 6 and 7 are deliberately excluded. See the module header
    -- for the reason each spare flag type is considered safe or unsafe.
    --
    -- Health pack markers are also enabled via:
    --   "eqip"/"powerups\\health pack"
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
            text = "Are you lost? Type 'navs' to see where to go next.",
            on_join = false, on_game_start = false, on_interval = true,
        },
    },
})

local progress = CheckpointProgress.new({
    -- checkpoint_index is nil when the player has completed the required
    -- checkpoints for the current lap. In that case, resolve the next
    -- checkpoint as the first one rather than returning no name.
    resolve_checkpoint_name = function(checkpoint_index)
        local name = checkpoint_index and track:checkpoint_name(checkpoint_index)
        return name or track:first_checkpoint_name()
    end,
})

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

-- Vehicle spawning is disabled while the vehicle type/allowlist issue is
-- being investigated. This was the state of the script when the work was
-- paused.
--
-- Uncomment this and the dofile above to continue the investigation.
-- local vehicle_spawns = VehicleSpawns.new({
--     red = {},
--     blue = {},
--     debug_log = true,
-- })

---@return number Required API version (200).
function GetRequiredVersion()
    return 200
end

---@param processId number The process ID of the server.
---@param game string The game being played ("PC" or "CE").
---@param persistent boolean True if the script is persistent.
function OnScriptLoad(processId, game, persistent)
    track:on_script_load()
    announcer:on_script_load()
    progress:on_script_load()
end

function OnScriptUnload()
    track:on_script_unload()
    announcer:on_script_unload()
    progress:on_script_unload()
end

---@param map string The name of the map being loaded.
function OnNewGame(map)
    track:on_new_game(map)
    announcer:on_new_game(map)
    progress:on_new_game(map)
    -- player_spawns:on_new_game(map)
    -- vehicle_spawns:on_new_game(map) -- disabled while vehicle spawning is investigated
end

---@param stage number 1 = game just ended, 2 = carnage report, 3 = players may quit.
function OnGameEnd(stage)
    announcer:on_game_end(stage)
    progress:on_game_end(stage)
end

---@param player number The joining player's memory id.
function OnPlayerJoin(player)
    announcer:on_player_join(player)
    progress:on_player_join(player)
end

---@param player number
function OnPlayerLeave(player)
    progress:on_player_leave(player)
end

---@param player number The chatting player's memory id.
---@param chat_type number 0 = Global, 1 = Team, 2 = Vehicle.
---@param message string The chat message.
---@return boolean|nil Return false to hide the "navs" command, or nil to leave the message unchanged.
function OnServerChat(player, chat_type, message)
    return track:on_server_chat(player, chat_type, message)
end