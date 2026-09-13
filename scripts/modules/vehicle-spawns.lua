--[[
    vehicle-spawns.lua - reusable Phasor Race vehicle-placement relocation module

    Relocates a map's placed vehicle objects -- the scenario tag's
    vehicles reflexive -- to a custom, team-aware set of coordinates
    and orientation. Only position and rotation are written. The
    placement's palette entry and everything else about it are left
    alone.

    This is not for type or quantity control. Race does not use a
    placement's stored type when deciding what to spawn. The loaded
    game variant's per-type count table is what actually governs
    which vehicle types appear, and how many. Use
    gametype-vehicles.lua for that.

    This module remains useful for relocating existing placements.

    The native engine reads scenario tag data directly. There is no
    runtime copy that needs to be rebuilt, so a write here is
    expected to take effect on the next vehicle spawn or respawn
    without sv_map_reset. That is the same mechanism as
    player-spawns.lua. Vehicle placements have not been independently
    re-tested the same way player starting locations were.

    This is a MODULE, not a standalone Phasor script. It does not
    define GetRequiredVersion() or OnScriptLoad(), so Phasor will not
    load it directly.

    HOW TO IMPORT
    =============

    See race-checkpoints.lua for why dofile() and getprofilepath() are
    used to load modules:

        local VehicleSpawns = dofile(
            getprofilepath() .. "scripts\\modules\\vehicle-spawns.lua"
        )

        local vehicles = VehicleSpawns.new({
            red = {
                {x = 100.5, y = -174.0, z = 0.74, yaw = 0},
            },
            blue = {
                {x = 49.6, y = -66.1, z = 0.85, yaw = 3.14},
            },
        })

        function GetRequiredVersion() return 200 end
        function OnNewGame(map)
            vehicles:on_new_game(map)
        end

    No other Phasor hooks are required.

    See ba-track-1.lua for a complete BoardingAction example. That
    map has no native vehicle placements, so it does not use this
    module.


    CONFIGURATION
    =============

    At least one of red/blue must be provided.

      red / blue
        Ordered lists of {x, y, z, yaw, pitch, roll} applied to that
        team's vehicle placements, in scenario/tag order. Every point
        needs x/y/z. yaw, pitch, and roll default to 0 (radians).
        pitch/roll of 0 is a level, grounded orientation for most
        vehicles.

      force_spawn_flags = false
        Experimental. When true, every placement this module
        relocates also gets all eight multiplayer_spawn_flags bits
        set (slayer/ctf/king/oddball allowed and default).

        There is no Race bit in this field, so this is a blunt
        attempt in case Race's eligibility check falls back to one
        of the named-mode bits. It may do nothing. Treat it as an
        experiment until a normally-dormant placement is shown to
        appear during Race with this option on.

      update_delay_ms = 250
        Delay after OnNewGame before writing. Same meaning as in
        player-spawns.lua.

      debug_log = false
        Logs every placement found while scanning, including entries
        that are not modified. Also prints each placement's raw
        multiplayer_spawn_flags value and a best-effort vehicle tag
        name.


    CAPACITY
    ========

    player-spawns.lua can promote extra capacity by claiming an unused
    gametype type slot. Vehicle placements have no equivalent
    structure. ScenarioVehicleMultiplayerSpawnFlags only has
    slayer/ctf/king/oddball allowed and default bits; there is no
    Race flag.

    Every vehicle placement is treated as eligible, because none of
    those bits distinguish Race from other modes. Capacity per team
    is therefore a hard ceiling: however many vehicle placements of
    that team already exist on the map. Extra configured points are
    logged and ignored.


    TEAM INDEX
    ==========

    multiplayer_team_index is an int8, a different field type from
    player_starting_locations' team index (uint16). The module
    currently treats 0 as red and 1 as blue, matching the HEK
    convention used by player-spawns.lua. Confirm that empirically
    on the map (which values cluster near which base) before trusting
    the assignment. debug_log prints each placement's raw team value.


    MEMORY LAYOUT
    =============

    The scenario structure was reconstructed from Invader's published
    HEK tag definitions (src/tag/hek/definition/scenario.json), then
    cross-checked against the Ghidra-confirmed
    NETGAME_FLAGS_OFFSET = 0x378 from race-checkpoints.lua.

    Computing forward through the preceding fields lands on the
    vehicles reflexive at 0x240.

    ScenarioVehicle is 0x78 bytes:

      +0x00  type                    uint16, vehicle_palette index
                                     (not written; Race does not use
                                     this for spawn type)
      +0x02  name                    uint16
      +0x04  not_placed              uint16
      +0x06  desired_permutation     int16
      +0x08  position.x              float
      +0x0C  position.y              float
      +0x10  position.z              float
      +0x14  rotation.yaw            float, radians
      +0x18  rotation.pitch          float, radians
      +0x1C  rotation.roll           float, radians
      +0x48  body_vitality           float
      +0x4C  flags                   uint32
      +0x58  multiplayer_team_index  int8
      +0x5A  multiplayer_spawn_flags uint16

    Spawn-flag bits, LSB first, per Invader:

      bit 0   slayer_default
      bit 1   ctf_default
      bit 2   king_default
      bit 3   oddball_default
      bits 4-7 unused
      bit 8   slayer_allowed
      bit 9   ctf_allowed
      bit 10  king_allowed
      bit 11  oddball_allowed

    vehicle_palette (0x30 bytes) is at scenario offset 0x24C. The
    TagDependency path pointer is only populated in uncompiled HEK
    tags. At runtime the lookup follows tag_id at +0xC into the
    global tag table. That path is used only for debug logging.
]]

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

-- All eight named ScenarioVehicleMultiplayerSpawnFlags bits (LSB first,
-- per Invader's tag definition). See force_spawn_flags in the file
-- header: there is no Race bit, so setting all of them is experimental.
local SPAWN_FLAG_SLAYER_DEFAULT = 0x0001
local SPAWN_FLAG_CTF_DEFAULT = 0x0002
local SPAWN_FLAG_KING_DEFAULT = 0x0004
local SPAWN_FLAG_ODDBALL_DEFAULT = 0x0008
local SPAWN_FLAG_SLAYER_ALLOWED = 0x0100
local SPAWN_FLAG_CTF_ALLOWED = 0x0200
local SPAWN_FLAG_KING_ALLOWED = 0x0400
local SPAWN_FLAG_ODDBALL_ALLOWED = 0x0800
local FORCE_SPAWN_FLAGS_MASK = SPAWN_FLAG_SLAYER_DEFAULT + SPAWN_FLAG_CTF_DEFAULT
    + SPAWN_FLAG_KING_DEFAULT + SPAWN_FLAG_ODDBALL_DEFAULT + SPAWN_FLAG_SLAYER_ALLOWED
    + SPAWN_FLAG_CTF_ALLOWED + SPAWN_FLAG_KING_ALLOWED + SPAWN_FLAG_ODDBALL_ALLOWED

local DEFAULT_UPDATE_DELAY_MS = 250

-- Combine two integers with bitwise OR.
--
-- Implemented with arithmetic because bitwise operators are not
-- available in this Lua environment. Used only for force_spawn_flags,
-- where the existing value may already overlap with the bits being
-- set -- plain addition would double-count any overlapping bit.
local function bit_bor(a, b)
    local result, bit_value = 0, 1
    while a > 0 or b > 0 do
        local abit, bbit = a % 2, b % 2
        if abit == 1 or bbit == 1 then
            result = result + bit_value
        end
        a = math.floor(a / 2)
        b = math.floor(b / 2)
        bit_value = bit_value * 2
    end
    return result
end

-- Find the scenario tag data.
--
-- This is the same tag-table lookup used by race-checkpoints.lua. It is
-- deliberately duplicated so the modules remain self-contained.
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

-- Read a null-terminated C string.
--
-- readstring here returns a fixed-length byte range rather than
-- stopping at a null terminator, so this trims at the first embedded
-- \0 itself.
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

-- Describe a vehicle_palette entry's tag path for debug logging.
--
-- Never used for anything that affects behavior, and never allowed
-- to raise.
--
-- Does not read the path directly off the palette entry's TagDependency
-- (+0x4/+0x8, path_pointer/path_size). Those only get populated in the
-- uncompiled HEK editing-time tag format. Once a map is compiled, tag
-- references resolve to a tag_id (+0xC) instead, and the path text is
-- not necessarily present there at runtime. Live testing on this map
-- read path_pointer back as 0 for every entry. Instead, follow tag_id
-- into the global tag table -- the same one get_scenario_tag_data
-- walks -- where the path string lives at +0x10, next to the tag data
-- pointer at +0x14.
local function describe_vehicle_type(scenario, palette_index)
    local ok, name = pcall(function()
        local palette_count = readdword(scenario + VEHICLE_PALETTE_OFFSET)
        local palette = readdword(scenario + VEHICLE_PALETTE_OFFSET + 4)
        if palette_index >= palette_count then
            hprintf(string.format(
                "[VEHICLE-SPAWNS-DEBUG] palette#%d: index >= palette_count (%d)", palette_index, palette_count
            ))
            return nil
        end
        local entry = palette + palette_index * VEHICLE_PALETTE_SIZE
        local tag_id = readdword(entry + 0xC)
        hprintf(string.format(
            "[VEHICLE-SPAWNS-DEBUG] palette#%d: palette=0x%X entry=0x%X tag_id=0x%X",
            palette_index, palette, entry, tag_id
        ))
        if tag_id == 0 or tag_id == 0xFFFFFFFF then
            return nil
        end
        -- A Halo tag id packs a table index in its low 16 bits and a
        -- generation "salt" in its high 16 bits -- only the index matters
        -- for locating the entry.
        local table_index = tag_id % 0x10000
        local tag_table = readdword(0x40440000)
        local tag_entry = tag_table + table_index * 0x20
        local path_pointer = readdword(tag_entry + 0x10)
        hprintf(string.format(
            "[VEHICLE-SPAWNS-DEBUG] palette#%d: table_index=%d tag_table=0x%X tag_entry=0x%X path_pointer=0x%X",
            palette_index, table_index, tag_table, tag_entry, path_pointer
        ))
        -- Phasor's readstring caps reads at 160 characters -- well over
        -- any realistic Halo tag path length, so this isn't a truncation
        -- concern in practice, just a hard ceiling to stay under.
        return read_cstring(path_pointer, 128)
    end)
    if ok and not name then
        hprintf(string.format("[VEHICLE-SPAWNS-DEBUG] palette#%d: resolved to nil (see reasons above)", palette_index))
    elseif not ok then
        hprintf(string.format("[VEHICLE-SPAWNS-DEBUG] palette#%d: pcall error: %s", palette_index, tostring(name)))
    end
    if ok and name then
        return name
    end
    return string.format("palette#%d", palette_index)
end

-- Write a placement's position and orientation.
--
-- Deliberately does not touch +0x00 (type/palette index). Which
-- vehicle spawns there is left exactly as the map defines it.
local function write_point(entry, point)
    writefloat(entry + POSITION_OFFSET, point.x)
    writefloat(entry + POSITION_OFFSET + 0x4, point.y)
    writefloat(entry + POSITION_OFFSET + 0x8, point.z)
    writefloat(entry + ROTATION_OFFSET, point.yaw or 0.0)
    writefloat(entry + ROTATION_OFFSET + 0x4, point.pitch or 0.0)
    writefloat(entry + ROTATION_OFFSET + 0x8, point.roll or 0.0)
end

local next_instance_id = 0

-- Create a vehicle-spawns instance.
function VehicleSpawns.new(config)
    assert(config and (config.red or config.blue),
        "VehicleSpawns.new requires config.red and/or config.blue (a non-empty list)")

    next_instance_id = next_instance_id + 1
    local self = setmetatable({}, VehicleSpawns)

    self.red = config.red or {}
    self.blue = config.blue or {}
    self.force_spawn_flags = config.force_spawn_flags or false
    self.update_delay_ms = config.update_delay_ms or DEFAULT_UPDATE_DELAY_MS
    self.debug_log = config.debug_log or false

    self._deferred_update_fn = string.format("__VehicleSpawns_%d_DeferredUpdate", next_instance_id)
    _G[self._deferred_update_fn] = function() return self:_deferred_apply() end

    return self
end

-- Relocate each team's configured vehicle placements.
--
-- Scans the vehicles reflexive, buckets entries by team, and writes
-- each team's configured points onto that team's entries in tag order.
-- No promotion or demotion -- see the file header for why vehicle
-- placements cannot support that.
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

    local team_config = {[TEAM_INDEX_RED] = self.red, [TEAM_INDEX_BLUE] = self.blue}
    local team_slots = {[TEAM_INDEX_RED] = {}, [TEAM_INDEX_BLUE] = {}}

    for index = 0, count - 1 do
        local entry = entries + index * VEHICLE_SIZE
        local team = readword(entry + TEAM_INDEX_OFFSET)

        if self.debug_log then
            hprintf(string.format(
                "[VEHICLE-SPAWNS] #%d team=%d vehicle=%s pos=(%.3f, %.3f, %.3f) spawn_flags=0x%04X",
                index, team, describe_vehicle_type(scenario, readword(entry + TYPE_OFFSET)),
                readfloat(entry + POSITION_OFFSET), readfloat(entry + POSITION_OFFSET + 0x4), readfloat(entry + POSITION_OFFSET + 0x8),
                readword(entry + SPAWN_FLAGS_OFFSET)
            ))
        end

        if team_config[team] then
            team_slots[team][#team_slots[team] + 1] = entry
        end
    end

    for team, name in pairs({[TEAM_INDEX_RED] = "red", [TEAM_INDEX_BLUE] = "blue"}) do
        local configured = team_config[team]
        local native = team_slots[team]
        local applied = math.min(#configured, #native)

        for i = 1, applied do
            write_point(native[i], configured[i])
            if self.force_spawn_flags then
                local current = readword(native[i] + SPAWN_FLAGS_OFFSET)
                writeword(native[i] + SPAWN_FLAGS_OFFSET, bit_bor(current, FORCE_SPAWN_FLAGS_MASK))
            end
        end

        local left_at_original = #native - applied
        local ignored = #configured - applied

        hprintf(string.format(
            "[vehicle-spawns] %s: relocated %d/%d configured point(s) onto %d native placement(s)."
                .. (left_at_original > 0 and string.format(" %d placement(s) left at original position.", left_at_original) or "")
                .. (ignored > 0 and string.format(" %d configured point(s) had no placement available, ignored.", ignored) or ""),
            name, applied, #configured, #native
        ))
    end
end

-- Apply the relocation once the deferred timer fires.
function VehicleSpawns:_deferred_apply()
    self:_apply()
    return false
end

-- Called from the consuming script's OnNewGame.
function VehicleSpawns:on_new_game(map)
    registertimer(self.update_delay_ms, self._deferred_update_fn)
end

return VehicleSpawns
