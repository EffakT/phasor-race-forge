-- vehicle-spawns.lua [WIP]
--
-- Relocates existing vehicle placements from the scenario tag.
-- This only changes position and rotation; the vehicle type and other
-- placement data are left untouched.
--
-- This is a module, not a standalone script.
--
-- Example:
--
-- local VehicleSpawns = dofile(getprofilepath() .. "scripts\\modules\\vehicle-spawns.lua")
--
-- local vehicles = VehicleSpawns.new({
--     red = {
--         {x = 100.5, y = -174.0, z = 0.74, yaw = 0},
--     },
--     blue = {
--         {x = 49.6, y = -66.1, z = 0.85, yaw = 3.14},
--     },
-- })
--
-- function GetRequiredVersion() return 200 end
-- function OnNewGame(map) vehicles:on_new_game(map) end
--
-- Vehicle placements don't have the same spare capacity that player
-- spawns do, so this can only move existing placements. If more points
-- are configured than there are native placements for that team, the
-- excess points are ignored.
--
-- Team values are currently assumed to be:
--     0 = red
--     1 = blue
--
-- This has not yet been confirmed in-game for vehicle placements.
--
-- ScenarioVehicle layout:
--
--     +0x00 type                    uint16
--     +0x02 name                    uint16
--     +0x04 not_placed              uint16
--     +0x06 desired_permutation     int16
--     +0x08 position.x              float
--     +0x0C position.y              float
--     +0x10 position.z              float
--     +0x14 rotation.yaw             float
--     +0x18 rotation.pitch           float
--     +0x1C rotation.roll            float
--     +0x48 body_vitality            float
--     +0x4C flags                   uint32
--     +0x58 multiplayer_team_index  int8
--     +0x5A multiplayer_spawn_flags uint16
--
-- The vehicles reflexive starts at 0x240 and each entry is 0x78 bytes.

local VehicleSpawns = {}

VehicleSpawns.__index = VehicleSpawns

local VEHICLES_OFFSET = 0x240
local VEHICLE_SIZE = 0x78

local VEHICLE_PALETTE_OFFSET = 0x24C
local VEHICLE_PALETTE_SIZE = 0x30

local TYPE_OFFSET = 0x00
local POSITION_OFFSET = 0x08
local ROTATION_OFFSET = 0x14

local TEAM_INDEX_OFFSET = 0x58
local SPAWN_FLAGS_OFFSET = 0x5A

local TEAM_INDEX_RED = 0
local TEAM_INDEX_BLUE = 1

-- All named multiplayer spawn flags.
-- There is no race-specific bit here, so force_spawn_flags is only
-- an experiment to see whether Race uses any of these flags indirectly.

local SPAWN_FLAG_SLAYER_DEFAULT = 0x0001
local SPAWN_FLAG_CTF_DEFAULT = 0x0002
local SPAWN_FLAG_KING_DEFAULT = 0x0004
local SPAWN_FLAG_ODDBALL_DEFAULT = 0x0008

local SPAWN_FLAG_SLAYER_ALLOWED = 0x0100
local SPAWN_FLAG_CTF_ALLOWED = 0x0200
local SPAWN_FLAG_KING_ALLOWED = 0x0400
local SPAWN_FLAG_ODDBALL_ALLOWED = 0x0800

local FORCE_SPAWN_FLAGS_MASK =
    SPAWN_FLAG_SLAYER_DEFAULT
    + SPAWN_FLAG_CTF_DEFAULT
    + SPAWN_FLAG_KING_DEFAULT
    + SPAWN_FLAG_ODDBALL_DEFAULT
    + SPAWN_FLAG_SLAYER_ALLOWED
    + SPAWN_FLAG_CTF_ALLOWED
    + SPAWN_FLAG_KING_ALLOWED
    + SPAWN_FLAG_ODDBALL_ALLOWED

local DEFAULT_UPDATE_DELAY_MS = 250

-- Lua doesn't have bitwise operators here, so do a simple OR manually.

local function bit_bor(a, b)

    local result = 0
    local bit_value = 1

    while a > 0 or b > 0 do

        local abit = a % 2
        local bbit = b % 2

        if abit == 1 or bbit == 1 then
            result = result + bit_value
        end

        a = math.floor(a / 2)
        b = math.floor(b / 2)

        bit_value = bit_value * 2

    end

    return result

end

-- Find the loaded scenario tag and return its tag data address.

local function get_scenario_tag_data()

    local tag_table = readdword(0x40440000)
    local tag_count = readword(0x4044000C)

    for index = 0, tag_count - 1 do

        local tag = tag_table + index * 0x20
        local tag_class = string.reverse(readstring(tag, 4))

        if tag_class == "scnr" then
            return readdword(tag + 0x14)
        end

    end

end

-- Read a null-terminated string from memory.

local function read_cstring(address, max_length)

    if address == 0 then
        return nil
    end

    local raw = readstring(address, max_length)
    local null_pos = raw:find("\0", 1, true)

    if null_pos then
        return raw:sub(1, null_pos - 1)
    end

    return raw

end

-- Try to resolve a vehicle palette entry to its tag path.
-- This is only used for debug output.

local function describe_vehicle_type(scenario, palette_index)

    local ok, name = pcall(function()

        local palette_count = readdword(scenario + VEHICLE_PALETTE_OFFSET)
        local palette = readdword(scenario + VEHICLE_PALETTE_OFFSET + 4)

        if palette_index >= palette_count then

            hprintf(string.format(
                "[VEHICLE-SPAWNS-DEBUG] palette#%d: index >= palette_count (%d)",
                palette_index,
                palette_count
            ))

            return nil

        end

        local entry = palette + palette_index * VEHICLE_PALETTE_SIZE
        local tag_id = readdword(entry + 0xC)

        hprintf(string.format(
            "[VEHICLE-SPAWNS-DEBUG] palette#%d: palette=0x%X entry=0x%X tag_id=0x%X",
            palette_index,
            palette,
            entry,
            tag_id
        ))

        if tag_id == 0 or tag_id == 0xFFFFFFFF then
            return nil
        end

        -- The low 16 bits contain the tag table index.

        local table_index = tag_id % 0x10000
        local tag_table = readdword(0x40440000)
        local tag_entry = tag_table + table_index * 0x20
        local path_pointer = readdword(tag_entry + 0x10)

        hprintf(string.format(
            "[VEHICLE-SPAWNS-DEBUG] palette#%d: table_index=%d tag_table=0x%X tag_entry=0x%X path_pointer=0x%X",
            palette_index,
            table_index,
            tag_table,
            tag_entry,
            path_pointer
        ))

        return read_cstring(path_pointer, 128)

    end)

    if ok and name then
        return name
    end

    if not ok then

        hprintf(string.format(
            "[VEHICLE-SPAWNS-DEBUG] palette#%d: %s",
            palette_index,
            tostring(name)
        ))

    end

    return string.format("palette#%d", palette_index)

end

-- Write a position and rotation without changing the vehicle type.

local function write_point(entry, point)

    writefloat(entry + POSITION_OFFSET, point.x)
    writefloat(entry + POSITION_OFFSET + 0x4, point.y)
    writefloat(entry + POSITION_OFFSET + 0x8, point.z)

    writefloat(entry + ROTATION_OFFSET, point.yaw or 0.0)
    writefloat(entry + ROTATION_OFFSET + 0x4, point.pitch or 0.0)
    writefloat(entry + ROTATION_OFFSET + 0x8, point.roll or 0.0)

end

local next_instance_id = 0

function VehicleSpawns.new(config)

    assert(
        config and (config.red or config.blue),
        "VehicleSpawns.new requires config.red and/or config.blue"
    )

    next_instance_id = next_instance_id + 1

    local self = setmetatable({}, VehicleSpawns)

    self.red = config.red or {}
    self.blue = config.blue or {}

    self.force_spawn_flags = config.force_spawn_flags or false
    self.update_delay_ms = config.update_delay_ms or DEFAULT_UPDATE_DELAY_MS
    self.debug_log = config.debug_log or false

    self._deferred_update_fn = string.format(
        "__VehicleSpawns_%d_DeferredUpdate",
        next_instance_id
    )

    _G[self._deferred_update_fn] = function()
        return self:_deferred_apply()
    end

    return self

end

-- Find the existing vehicle placements for each team and move them to
-- the configured positions.

function VehicleSpawns:_apply()

    local scenario = get_scenario_tag_data()

    if not scenario or scenario == 0 then

        hprintf("[vehicle-spawns] Scenario tag data was not found.")
        return

    end

    local count = readdword(scenario + VEHICLES_OFFSET)
    local entries = readdword(scenario + VEHICLES_OFFSET + 4)

    if count == 0 or entries == 0 then

        hprintf("[vehicle-spawns] Scenario has no vehicle placements.")
        return

    end

    local team_config = {
        [TEAM_INDEX_RED] = self.red,
        [TEAM_INDEX_BLUE] = self.blue
    }

    local team_slots = {
        [TEAM_INDEX_RED] = {},
        [TEAM_INDEX_BLUE] = {}
    }

    for index = 0, count - 1 do

        local entry = entries + index * VEHICLE_SIZE
        local team = readword(entry + TEAM_INDEX_OFFSET)

        if self.debug_log then

            hprintf(string.format(
                "[VEHICLE-SPAWNS] #%d team=%d vehicle=%s pos=(%.3f, %.3f, %.3f) spawn_flags=0x%04X",
                index,
                team,
                describe_vehicle_type(scenario, readword(entry + TYPE_OFFSET)),
                readfloat(entry + POSITION_OFFSET),
                readfloat(entry + POSITION_OFFSET + 0x4),
                readfloat(entry + POSITION_OFFSET + 0x8),
                readword(entry + SPAWN_FLAGS_OFFSET)
            ))

        end

        if team_config[team] then
            team_slots[team][#team_slots[team] + 1] = entry
        end

    end

    for team, name in pairs({
        [TEAM_INDEX_RED] = "red",
        [TEAM_INDEX_BLUE] = "blue"
    }) do

        local configured = team_config[team]
        local native = team_slots[team]

        local applied = math.min(#configured, #native)

        for i = 1, applied do

            write_point(native[i], configured[i])

            if self.force_spawn_flags then

                local current = readword(native[i] + SPAWN_FLAGS_OFFSET)

                writeword(
                    native[i] + SPAWN_FLAGS_OFFSET,
                    bit_bor(current, FORCE_SPAWN_FLAGS_MASK)
                )

            end

        end

        local left_at_original = #native - applied
        local ignored = #configured - applied

        hprintf(string.format(
            "[vehicle-spawns] %s: relocated %d/%d configured point(s) onto %d native placement(s)."
                .. (left_at_original > 0 and string.format(
                    " %d placement(s) left at original position.",
                    left_at_original
                ) or "")
                .. (ignored > 0 and string.format(
                    " %d configured point(s) had no placement available, ignored.",
                    ignored
                ) or ""),
            name,
            applied,
            #configured,
            #native
        ))

    end

end

-- Delay the update until the scenario is ready.

function VehicleSpawns:_deferred_apply()

    self:_apply()

    return false

end

-- Call this from OnNewGame.

function VehicleSpawns:on_new_game(map)

    registertimer(
        self.update_delay_ms,
        self._deferred_update_fn
    )

end

return VehicleSpawns