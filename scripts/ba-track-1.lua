--[[
    ba-track-1.lua - BoardingAction Race track #1

    Track design by HR Bugz.

    Entry-point script for this track. The track configuration lives
    here, while the actual memory manipulation is handled by the
    individual modules.

    This currently uses:

      - race-checkpoints.lua
      - announcements.lua
      - checkpoint-progress.lua
      - player-spawns.lua
      - gametype-vehicles.lua
      - gametype-race.lua
      - dynamic-race-laps.lua
      - custom-vehicle-spawns.lua
      - vehicle-portals.lua
      - vehicle-flingers.lua
      - object-table.lua

    Each module is independent, so this script only needs to configure
    them and forward the Phasor callbacks they use. See the individual
    module headers for how each one works.

    BoardingAction has no native vehicle placements (the scenario
    vehicles reflexive count is 0), so:

      - custom-vehicle-spawns.lua creates the fleet with createobject
        (row 1 chain Warthogs, row 2 Rocket Warthogs)
      - gametype-vehicles.lua is still wired, with every count set to 0,
        so Race does not also stamp variant vehicles on top
      - vehicle-spawns.lua is unused, because there is nothing to
        relocate

    gametype-race.lua writes Race rules onto the loaded variant (race
    type, timers, weapons, shields, HUD indicator, lives).
    dynamic-race-laps.lua owns score_limit from player-count bands --
    omit score_limit on gametype-race when both are wired. The engine
    cap is live; client HUD is a join-time snapshot and is not pushed
    mid-round.

    The only other reflexive with spare capacity was scenery. Using that
    would mean splitting the scenery array and removing existing
    scenery, which is more invasive than anything else here, so it is
    not used.

    Native teleporters on this map only move the player's biped,
    leaving any vehicle they were riding behind. vehicle-portals.lua
    moves the whole vehicle through the A-South, B-South, and A-Lower
    teleporters.

    vehicle-flingers.lua provides two launch pads near spawn. Each one
    teleports an occupied vehicle straight up, then launches it outward
    with a spin.

    See bg-track-1.lua for a thinner Blood Gulch example that uses the
    same modules without custom vehicles, portals, or flingers.
]]

local RaceCheckpoints = dofile(getprofilepath() .. "scripts\\modules\\race-checkpoints.lua")
local Announcements = dofile(getprofilepath() .. "scripts\\modules\\announcements.lua")
local CheckpointProgress = dofile(getprofilepath() .. "scripts\\modules\\checkpoint-progress.lua")
local PlayerSpawns = dofile(getprofilepath() .. "scripts\\modules\\player-spawns.lua")
local GametypeVehicles = dofile(getprofilepath() .. "scripts\\modules\\gametype-vehicles.lua")
local CustomVehicleSpawns = dofile(getprofilepath() .. "scripts\\modules\\custom-vehicle-spawns.lua")
local VehiclePortals = dofile(getprofilepath() .. "scripts\\modules\\vehicle-portals.lua")
local VehicleFlingers = dofile(getprofilepath() .. "scripts\\modules\\vehicle-flingers.lua")
local ObjectTable = dofile(getprofilepath() .. "scripts\\modules\\object-table.lua")
local GametypeRace = dofile(getprofilepath() .. "scripts\\modules\\gametype-race.lua")
local DynamicRaceLaps = dofile(getprofilepath() .. "scripts\\modules\\dynamic-race-laps.lua")

local WARTHOG_TAG_NAME = "vehicles\\warthog\\mp_warthog"
local ROCKET_WARTHOG_TAG_NAME = "vehicles\\rwarthog\\rwarthog"

local nav_points = {
    {idx = 1,  name = "To A-Center closest to Spawn",                  x = -33.823, y = -31.392, z = 63.211},
    {idx = 2,  name = "Straight Ahead - A-Center",                     x = -33.870, y = -5.182,  z = 63.211},
    {idx = 3,  name = "Continue Straight - A-Center",                  x = -33.160, y = 14.814,  z = 63.211},
    {idx = 4,  name = "Bit to the Right",                              x = -25.281, y = 25.647,  z = 63.211, facing = math.rad(-45)},
    {idx = 5,  name = "Right and through Teleport to B-South",         x = -19.502, y = 47.828,  z = 63.200, facing = math.rad(-90)},
    {idx = 6,  name = "Slight Right",                                  x = 41.720,  y = 38.388, z = 63.200, facing = math.rad(45)},
    {idx = 7,  name = "Straight ahead",                                x = 47.800,  y = 43.102,  z = 63.211, facing = math.rad(-45)},
    {idx = 8,  name = "Hard Left - JUMP",                              x = 47.519,  y = 50.521,  z = 65.681, facing = math.rad(45)},
    {idx = 9,  name = "Left to B-South - Left Corner",                 x = 36.076,  y = 71.925,  z = 65.681},
    {idx = 10, name = "Hard Right to B-South - Right Corner",          x = 73.165,  y = 79.027,  z = 65.681, facing = math.rad(45)},
    {idx = 11, name = "Right and Down",                                x = 74.802,  y = 41.745,  z = 63.201},
    {idx = 12, name = "Right to B-Center",                             x = 56.914,  y = 31.589,  z = 63.221, facing = math.rad(-45)},
    {idx = 13, name = "Straight ahead B-Center",                       x = 56.895,  y = 19.265,  z = 63.221, facing = math.rad(45)},
    {idx = 14, name = "Mild-Hard Left",                                x = 74.652,  y = 4.979,   z = 63.221, facing = math.rad(45)},
    {idx = 15, name = "Slight Right to B-Center",                      x = 57.343,  y = -18.484, z = 63.221, facing = math.rad(45)},
    {idx = 16, name = "Left To B-North Left Side",                     x = 73.981,  y = -56.333, z = 63.221, facing = math.rad(-45)},
    {idx = 17, name = "Right to B-North Right Side",                   x = 38.053,  y = -57.480, z = 63.221, facing = math.rad(45)},
    {idx = 18, name = "Right towards B-North",                         x = 36.927,  y = -12.883, z = 63.221},
    {idx = 19, name = "Straight - Past Teleport, Loop back to Teleport on Left", x = 34.363, y = 26.969, z = 63.221, bearing = math.rad(270)},
    {idx = 20, name = "Through B-South Teleport and slight left",      x = -17.795, y = 13.301,  z = 63.221,
        identifier_x = 34.16, identifier_y = 3.44, identifier_z = 63.221},
    {idx = 21, name = "Straight ahead",                                x = -16.089, y = -6.716,  z = 63.221},
    {idx = 22, name = "Straight Ahead - A Left Corner",                x = -15.873, y = -44.043, z = 63.221},
    {idx = 23, name = "Hard Right - A Right Corner",                   x = -51.997, y = -44.114, z = 63.221},
    {idx = 24, name = "Hard Right - stay close to left edge",          x = -54.316, y = -4.579,  z = 63.221},
    {idx = 25, name = "Straight Ahead to Left - Spin Down",            x = -54.387, y = 56.707,  z = 63.221},
    {idx = 26, name = "Drive Down With a Spin to the left corner",     x = -55.939, y = 96.270,  z = 47.451},
    {idx = 27, name = "Hard Right to A-Lower Center",                  x = -37.782, y = 75.462,  z = 47.451},
    {idx = 28, name = "Hard Left to A-Lower Right Corner",             x = -20.095, y = 93.854,  z = 47.451},
    {idx = 29, name = "Go Through A-Lower Teleport",                   x = -23.384, y = 60.236,  z = 63.221,
        identifier_x = -20.036, identifier_y = 66.146, identifier_z = 47.511},
    {idx = 30, name = "Slight Right heading to Nav Right of Center - THE GAUNTLET",
        x = -46.481, y = 15.619, z = 63.221},
    {idx = 31, name = "Slight Left heading to Nav Left of Center - THE GAUNTLET",
        x = -25.286, y = 6.313, z = 63.221},
    {idx = 32, name = "Straight Ahead Left of A then right of A for Lap",
        x = -28.008, y = -38.327, z = 63.221},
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
    },
})

local progress = CheckpointProgress.new({
    -- Same nav_points table as the track. The module resolves names,
    -- marker-center positions, and the optional next-checkpoint drops.
    nav_points = nav_points,
    race_track = track,

    -- Opt-in: typing "nav" repeats the next-checkpoint chat line and
    -- drops the powerup identifier.
    next_chat_command = "nav",
})

local player_spawns = PlayerSpawns.new({
    red = {
        -- Centre: -46.348, -69.273, 65.701
        {x = -47.348, y = -70.273, z = 65.701, facing = 1.7453},
        {x = -47.015, y = -70.273, z = 65.701, facing = 1.7453},
        {x = -46.682, y = -70.273, z = 65.701, facing = 1.7453},
        {x = -46.348, y = -70.273, z = 65.701, facing = 1.7453},
        {x = -46.015, y = -70.273, z = 65.701, facing = 1.7453},
        {x = -45.682, y = -70.273, z = 65.701, facing = 1.7453},
        {x = -45.348, y = -70.273, z = 65.701, facing = 1.7453},
        {x = -47.348, y = -69.873, z = 65.701, facing = 1.7453},
        {x = -47.015, y = -69.873, z = 65.701, facing = 1.7453},
        {x = -46.682, y = -69.873, z = 65.701, facing = 1.7453},
        {x = -46.348, y = -69.873, z = 65.701, facing = 1.7453},
        {x = -46.015, y = -69.873, z = 65.701, facing = 1.7453},
        {x = -45.682, y = -69.873, z = 65.701, facing = 1.7453},
        {x = -45.348, y = -69.873, z = 65.701, facing = 1.7453},
        {x = -47.348, y = -69.473, z = 65.701, facing = 1.7453},
        {x = -47.015, y = -69.473, z = 65.701, facing = 1.7453},
    },
    blue = {
        -- Centre: -26.498, -69.195, 65.701
        {x = -27.498, y = -70.195, z = 65.701, facing = 1.7453},
        {x = -27.165, y = -70.195, z = 65.701, facing = 1.7453},
        {x = -26.832, y = -70.195, z = 65.701, facing = 1.7453},
        {x = -26.498, y = -70.195, z = 65.701, facing = 1.7453},
        {x = -26.165, y = -70.195, z = 65.701, facing = 1.7453},
        {x = -25.832, y = -70.195, z = 65.701, facing = 1.7453},
        {x = -25.498, y = -70.195, z = 65.701, facing = 1.7453},
        {x = -27.498, y = -69.795, z = 65.701, facing = 1.7453},
        {x = -27.165, y = -69.795, z = 65.701, facing = 1.7453},
        {x = -26.832, y = -69.795, z = 65.701, facing = 1.7453},
        {x = -26.498, y = -69.795, z = 65.701, facing = 1.7453},
        {x = -26.165, y = -69.795, z = 65.701, facing = 1.7453},
        {x = -25.832, y = -69.795, z = 65.701, facing = 1.7453},
        {x = -25.498, y = -69.795, z = 65.701, facing = 1.7453},
        {x = -27.498, y = -69.395, z = 65.701, facing = 1.7453},
        {x = -27.165, y = -69.395, z = 65.701, facing = 1.7453},
    },
})

-- Vehicle pads in front of each team's spawn.
--
-- Same spawn centres and facing as the player spawns above.
-- Row 1 = chain Warthogs, row 2 = Rocket Warthogs.
--
-- The global object table is the real limit on how many vehicles can
-- be active. It is not a vehicle-specific limit. See
-- custom-vehicle-spawns.lua and object-table.lua.

local custom_vehicle_spawns = CustomVehicleSpawns.new({
    points = {
        -- red (centre: -46.348, -69.273, 65.701)
        {tag_name = WARTHOG_TAG_NAME,        x = -50.691, y = -61.915, z = 65.701, yaw = 1.7453},
        {tag_name = WARTHOG_TAG_NAME,        x = -47.737, y = -61.394, z = 65.701, yaw = 1.7453},
        {tag_name = WARTHOG_TAG_NAME,        x = -44.783, y = -60.874, z = 65.701, yaw = 1.7453},
        {tag_name = ROCKET_WARTHOG_TAG_NAME, x = -51.212, y = -58.961, z = 65.701, yaw = 1.7453},
        {tag_name = ROCKET_WARTHOG_TAG_NAME, x = -48.258, y = -58.440, z = 65.701, yaw = 1.7453},
        {tag_name = ROCKET_WARTHOG_TAG_NAME, x = -45.303, y = -57.919, z = 65.701, yaw = 1.7453},
        -- blue (centre: -26.498, -69.195, 65.701)
        {tag_name = WARTHOG_TAG_NAME,        x = -30.841, y = -61.837, z = 65.701, yaw = 1.7453},
        {tag_name = WARTHOG_TAG_NAME,        x = -27.887, y = -61.316, z = 65.701, yaw = 1.7453},
        {tag_name = WARTHOG_TAG_NAME,        x = -24.933, y = -60.796, z = 65.701, yaw = 1.7453},
        {tag_name = ROCKET_WARTHOG_TAG_NAME, x = -31.362, y = -58.883, z = 65.701, yaw = 1.7453},
        {tag_name = ROCKET_WARTHOG_TAG_NAME, x = -28.408, y = -58.362, z = 65.701, yaw = 1.7453},
        {tag_name = ROCKET_WARTHOG_TAG_NAME, x = -25.453, y = -57.841, z = 65.701, yaw = 1.7453},
    },
})

-- Native vehicle counts are all explicitly disabled.
--
-- BoardingAction doesn't have any native vehicle placements anyway.
-- Keeping the values explicit makes it clear that all vehicles on this
-- track come from custom-vehicle-spawns.lua.

local gametype_vehicles = GametypeVehicles.new({
    red = {warthog = 0, ghost = 0, tank = 0, rocket_warthog = 0, banshee = 0, turret = 0},
    blue = {warthog = 0, ghost = 0, tank = 0, rocket_warthog = 0, banshee = 0, turret = 0},
})

local vehicle_portals = VehiclePortals.new({
    portals = {
        -- Tele A-South -> Dest B-South
        {origin_x = -14.780, origin_y = 47.940, origin_z = 63.211, radius = 1.2,
         dest_x = 34.508, dest_y = 48.118, dest_z = 64.211},
        -- Tele B-South -> Dest A-South
        {origin_x = 34.16, origin_y = 3.44, origin_z = 63.221, radius = 1.2,
         dest_x = -14.532, dest_y = 18.518, dest_z = 64.211},
        -- Tele A-Lower -> Dest A-South
        {origin_x = -20.036, origin_y = 66.146, origin_z = 47.511, radius = 1.2,
         dest_x = -23.384, dest_y = 60.236, dest_z = 64.221},
    },
})

local vehicle_flingers = VehicleFlingers.new({
    flingers = {
        -- Ground trigger, teleport straight up, then launch outward
        -- with a slow roll. See vehicle-flingers.lua.
        {origin_x = -47.22, origin_y = -77.13, origin_z = 65.67, radius = 2.5,
         teleport_x = -47.22, teleport_y = -77.13, teleport_z = 90.00,
         boost_x = 0.82, boost_y = 0.82, boost_z = 0.035,
         spin_roll = 0.15},
        {origin_x = -26.426, origin_y = -76.732, origin_z = 65.67, radius = 2.5,
         teleport_x = -26.426, teleport_y = -76.732, teleport_z = 85.00,
         boost_x = -0.15, boost_y = 0.985, boost_z = 0.045,
         spin_roll = 0.15},
    },
})

-- Server console only: warns when the shared object table is near 2048.

local object_table = ObjectTable.new({})

-- score_limit is omitted on purpose -- dynamic-race-laps.lua owns it.
local gametype_race = GametypeRace.new({
    race_type = "sequential",
    team_scoring = "max",
    time_limit = 1200,
    respawn_time = 5,
    vehicle_respawn_time = 60,
    weapons = "human",
    shields = true,
    indicator = "none",
    lives = 0,
})

local dynamic_laps = DynamicRaceLaps.new({
    lap_limits = {
        {min_players = 1,  max_players = 4,  lap_limit = 5},
        {min_players = 5,  max_players = 8,  lap_limit = 10},
        {min_players = 9,  max_players = 12, lap_limit = 15},
        {min_players = 13, max_players = 16, lap_limit = 20},
    },
})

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
    object_table:on_script_load()
    gametype_vehicles:on_script_load()
    gametype_race:on_script_load()
    dynamic_laps:on_script_load()
end

function OnScriptUnload()
    track:on_script_unload()
    announcer:on_script_unload()
    progress:on_script_unload()
    object_table:on_script_unload()
    gametype_vehicles:on_script_unload()
    custom_vehicle_spawns:on_script_unload()
    gametype_race:on_script_unload()
    dynamic_laps:on_script_unload()
end

---@param map string The name of the map being loaded.
function OnNewGame(map)
    track:on_new_game(map)
    announcer:on_new_game(map)
    progress:on_new_game(map)
    player_spawns:on_new_game(map)
    gametype_vehicles:on_new_game(map)
    vehicle_portals:on_new_game(map)
    vehicle_flingers:on_new_game(map)
    object_table:on_new_game(map)
    custom_vehicle_spawns:on_new_game(map)
    gametype_race:on_new_game(map)
    dynamic_laps:on_new_game(map)
end

---@param player number The updating player's memory id.
function OnClientUpdate(player)
    vehicle_portals:on_client_update(player)
    vehicle_flingers:on_client_update(player)
end

---@param player number The interacting player's memory id.
---@param objid number The object being interacted with.
---@param mapid number The object's tag id.
---@return boolean|nil Return false to block picking up track markers, or nil to leave the interaction unchanged.
function OnObjectInteraction(player, objid, mapid)
    if track:on_object_interaction(player, objid, mapid) == false then
        return false
    end

    if vehicle_portals:on_object_interaction(player, objid, mapid) == false then
        return false
    end

    if vehicle_flingers:on_object_interaction(player, objid, mapid) == false then
        return false
    end

    return progress:on_object_interaction(player, objid, mapid)
end

---@param stage number 1 = game just ended, 2 = carnage report, 3 = players may quit.
function OnGameEnd(stage)
    announcer:on_game_end(stage)
    progress:on_game_end(stage)
    object_table:on_game_end(stage)
    dynamic_laps:on_game_end(stage)
end

---@param player number The joining player's memory id.
function OnPlayerJoin(player)
    announcer:on_player_join(player)
    progress:on_player_join(player)
    dynamic_laps:on_player_join(player)
end

---@param player number
function OnPlayerLeave(player)
    progress:on_player_leave(player)
    vehicle_portals:on_player_leave(player)
    dynamic_laps:on_player_leave(player)
end

---@param player number The chatting player's memory id.
---@param chat_type number 0 = Global, 1 = Team, 2 = Vehicle.
---@param message string The chat message.
---@return boolean|nil Return false to hide the "navs"/"nav" command, or nil to leave the message unchanged.
function OnServerChat(player, chat_type, message)
    -- Both handlers are cheap no-ops when their command doesn't match,
    -- so just run both instead of short-circuiting.
    local hide_navs = track:on_server_chat(player, chat_type, message) == false
    local hide_nav = progress:on_server_chat(player, chat_type, message) == false

    if hide_navs or hide_nav then
        return false
    end
end

---@param player number|nil nil when typed in the dedicated-server console.
---@param command string
---@return boolean|nil Return false to consume the "objects" command.
function OnServerCommand(player, command)
    return object_table:on_server_command(player, command)
end
