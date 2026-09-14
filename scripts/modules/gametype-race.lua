--[[
    gametype-race.lua - reusable Phasor module for Race-specific fields
    on the loaded gametype variant (race type, lap limit, team scoring,
    timers, weapons, shields, HUD indicator, lives).

    Sibling of gametype-vehicles.lua -- same 0x98 GameVariant blob,
    different offsets. This module never touches +0x60 / +0x64 (vehicle
    type/quantity) and never writes +0x30 (must stay Race = 5) or +0x34
    (team_play; too many spawn/score/radar readers to flip from here).

    Unset config fields are not written. 0 and false still count as set.
    An empty config is valid and is a no-op.

    If the same track also uses dynamic-race-laps.lua, omit score_limit
    here so that module owns the field.

    This file is a MODULE, not a runnable Phasor script -- it defines no
    GetRequiredVersion()/OnScriptLoad(), so Phasor will not load it
    directly.

    HOW TO IMPORT
    =============
    See race-checkpoints.lua's file header for the full explanation of why
    plain dofile/getprofilepath() is the right way to load a module here.

        local GametypeRace = dofile(getprofilepath() .. "scripts\\modules\\gametype-race.lua")

        local gametype_race = GametypeRace.new({
            score_limit = 5,
        })

        function GetRequiredVersion() return 200 end
        function OnScriptLoad(processId, game, persistent) gametype_race:on_script_load() end
        function OnNewGame(map) gametype_race:on_new_game(map) end
        function OnScriptUnload() gametype_race:on_script_unload() end

    Both OnScriptLoad and OnNewGame are required -- see WHY BOTH HOOKS
    below. OnScriptUnload restores the pre-module snapshot of every field
    this instance actually wrote.

    CONFIG OPTIONS (the table passed to GametypeRace.new)
    =======================================================
    Every omitted field is left exactly as the loaded variant already
    has it. This module does not write engine defaults, and it does not
    fill in values you did not set. No touch means no read-modify-write
    on that offset.

    Invalid values are logged and skipped. Every other field still
    applies.

    Optional (omit to leave untouched):
      - race_type -- "sequential" (alias "normal"), "any_order", or
        "rally". Numbers 0, 1, and 2 are also accepted. Touch legality
        is read live by CheckRaceCheckpointIsNext. Sequential lap-wrap
        anchors and rally's first flag are set in InitializeRaceEngine,
        which runs before OnNewGame -- see RACE TYPE TIMING.
      - score_limit -- integer laps, 1-255. Race's win condition.
        Compared live against each player's lap count (player+0xC6).
        Live-tested 2026-09-15: the dedicated server applies the written
        cap, and a joining client HUD shows that same cap.
      - team_scoring -- how teammates' laps become a team score:
          "minimum" / "min" / 0
          "maximum" / "max" / 1
          "sum" / 2
        Read live by ProcessRaceTeamScores. FFA is one player per team,
        so all three collapse to that player's laps.
      - time_limit -- round length in seconds. 0 is unlimited. Stored as
        ticks (seconds * 30).
      - respawn_time -- player respawn delay in seconds. Stored as ticks.
        The death handler still floors the timer it writes onto the
        player at 90 ticks (3 seconds), even if this field is lower.
      - vehicle_respawn_time -- vehicle idle-return delay in seconds.
        Stored as ticks. 0 disables that idle-return check.
        custom-vehicle-spawns.lua also reads this dword as its default
        pad delay.
      - weapons -- starting/weapon-set enum, applied at spawn:
          normal, pistols, rifles, plasma, sniper, no_sniping,
          rocket_launchers, shotguns, short_range, human, covenant,
          classic, heavy_weapons
        Numbers 0-12 are also accepted. This is not "no weapons"; 0 is
        Normal. plasma_weapons is an alias of plasma. convenant is
        accepted as a misspelling of covenant.
      - shields -- boolean. true = shields on, false = shields off. The
        variant bit is inverted (1 means off); this config value is the
        sensible one, not the raw bit.
      - indicator -- native waypoint HUD:
          "motion_tracker" / 0
          "nav_points" / 1
          "none" / 2
        ProcessVisibleGameWaypoints only draws Race nav points when this
        is nav_points.
      - lives -- integer. 0 is unlimited.
    Optional (default shown):
      - debug_log (false) -- logs each written field as
        name: <before> -> <after>.

    WHY BOTH HOOKS (OnScriptLoad AND OnNewGame)
    ============================================
    Unlike this project's scenario-tag modules (which only need
    on_new_game, since their target data isn't meaningfully
    available/relevant before a map's first round anyway), the loaded
    game variant is already sitting in memory by the time OnScriptLoad
    fires, and LoadGameEngineFromVariant copies the file variant over
    GAMETYPE_BASE at round load -- which would wipe an OnScriptLoad-only
    write. OnNewGame alone leaves the file values in memory after a
    mid-round sv_script_reload until the *next* round starts. Calling
    apply from both hooks closes both gaps. Idempotent and cheap either
    way -- no harm in writing the same value twice in a row.

    RACE TYPE TIMING
    ================
    g_nRaceType is GAMETYPE_BASE+0x7C, not a separate copy.
    CheckRaceCheckpointIsNext and HandleRaceLapComplete read that dword
    live, so a mid-round write changes touch rules immediately
    (sequential vs any-order vs rally).

    InitializeRaceEngine reads it once at round start to set lap anchors
    (sequential = first checkpoint index, any-order = -1) and to pick
    rally's first flag. That init runs before Phasor OnNewGame.
    race-checkpoints.lua's delayed map reset reloads the file variant
    and then fires OnNewGame again, so it does not make this write land
    before init either.

    Practical result with the same hook window as gametype-vehicles.lua:
      - score_limit, timers, weapons, shields, indicator, lives,
        team_scoring, and race_type touch rules: this round
      - sequential wrap / rally first-flag init: next native round

    BACKGROUND -- Ghidra on this retail binary, score_limit live-tested
    2026-09-15 (server win condition + joining-client HUD). Other fields
    have not had that join-HUD pass yet.

    GAMETYPE_BASE (0x671340) is the loaded game variant's base address --
    RETAIL Halo PC (haloded.exe) specifically. Same base as
    gametype-vehicles.lua. Identified by matching several fields at once
    (variant name, gametype enum, HUD indicator, score limit) and stable
    across server restarts. Community CE offset lists often use 0x5F5498
    for the same conceptual structure; that is a different binary and is
    not used here.

    LoadGameEngineFromVariant copies 0x26 dwords (0x98 bytes) into this
    blob at round load. That blob is not the only copy -- same layout
    also sits in the selected/mapcycle buffer (0x75F2E0), the staging
    buffer (0x75F380), and the live network-game struct at
    g_pNetworkGame+0x10C (score_limit = network+0x164). Client HUD reads
    its own loaded blob (halo.exe 0x6F1C88), filled by
    LoadGameEngineFromVariant at join/map start from the networked copy.
    This module writes every server copy of each configured field, then
    marks the network game-info dirty so message 0x21 can carry the
    join-time snapshot. Already-connected clients do not re-run
    LoadGameEngineFromVariant, so their HUD stays on whatever they
    joined with until they rejoin or a new round loads the variant
    again.

    Offsets from GAMETYPE_BASE that this module may write:
      +0x38  flags byte; bit 3 = shields off (inverted)
      +0x3C  indicator (byte)
      +0x48  respawn_time (dword ticks)
      +0x50  lives (byte, 0 = unlimited)
      +0x58  score_limit (engine reads a dword)
      +0x5C  weapons (byte)
      +0x68  vehicle_respawn_time (dword ticks)
      +0x78  time_limit (dword ticks, 0 = unlimited)
      +0x7C  race_type (engine reads a dword)
      +0x80  team_scoring (engine reads a dword)

    Community lists call score_limit / race_type / team_scoring bytes.
    The dedicated server compares them as dwords
    (CheckRaceCheckpointIsNext, InitializeRaceEngine,
    ProcessRaceTeamScores). This module writedword those three so
    leftover high bytes cannot make `== 2` fail.

    Never written here:
      +0x30  gametype enum (must stay 5 = Race)
      +0x34  team_play (read by checkpoint-progress.lua)
      +0x60 / +0x64  per-team vehicle counts (gametype-vehicles.lua;
             bits 0-3 are the vehicle-set nibble, 8 = custom packed
             counts)

    A mid-round apply does not retroactively change weapons already
    spawned into players' hands, or end a round that has already passed
    the previous score_limit.

    on_script_unload restores only the fields this instance wrote. It
    will not undo gametype-vehicles.lua.
]]

local GametypeRace = {}

GametypeRace.__index = GametypeRace

local GAMETYPE_BASE = 0x671340
local VARIANT_SELECTED = 0x75F2E0
local VARIANT_STAGING = 0x75F380
local NETWORK_GAME_PTR = 0x69B91C
local NETWORK_VARIANT_OFFSET = 0x10C
local NETWORK_INFO_FLAGS_OFFSET = 0x6
local NETWORK_MACHINES_DIRTY_OFFSET = 0xAE0
local GAME_TICKS_PER_SECOND = 30
local SHIELDS_OFF_BIT = 3

local RACE_TYPE_VALUES = {
    sequential = 0,
    normal = 0,
    any_order = 1,
    rally = 2,
}

local TEAM_SCORING_VALUES = {
    minimum = 0,
    min = 0,
    maximum = 1,
    max = 1,
    sum = 2,
}

local WEAPON_VALUES = {
    normal = 0,
    pistols = 1,
    rifles = 2,
    plasma = 3,
    plasma_weapons = 3,
    sniper = 4,
    no_sniping = 5,
    rocket_launchers = 6,
    shotguns = 7,
    short_range = 8,
    human = 9,
    covenant = 10,
    convenant = 10,
    classic = 11,
    heavy_weapons = 12,
}

local INDICATOR_VALUES = {
    motion_tracker = 0,
    nav_points = 1,
    none = 2,
}

local function is_integer(value)
    return type(value) == "number" and value == math.floor(value)
end

local function resolve_enum(map, min_n, max_n, value)
    if type(value) == "string" then
        local mapped = map[value]

        if mapped == nil then
            return nil, "is not a recognized value"
        end

        return mapped
    end

    if is_integer(value) and value >= min_n and value <= max_n then
        return value
    end

    return nil, "is not a recognized value"
end

local function resolve_int_range(value, min_n, max_n)
    if is_integer(value) and value >= min_n and value <= max_n then
        return value
    end

    return nil, string.format("is not an integer in range %d-%d", min_n, max_n)
end

local function resolve_seconds_to_ticks(value)
    if not is_integer(value) or value < 0 then
        return nil, "is not an integer number of seconds >= 0"
    end

    return value * GAME_TICKS_PER_SECOND
end

local function byte_bit_is_set(value, bit_index)
    return math.floor(value / (2 ^ bit_index)) % 2 == 1
end

local function set_byte_bit(value, bit_index, bit_on)
    local bit_val = 2 ^ bit_index
    local is_set = byte_bit_is_set(value, bit_index)

    if bit_on and not is_set then
        return value + bit_val
    end

    if (not bit_on) and is_set then
        return value - bit_val
    end

    return value
end

local function for_each_variant_base(fn)
    fn(GAMETYPE_BASE)
    fn(VARIANT_SELECTED)
    fn(VARIANT_STAGING)

    local ok, net = pcall(readdword, NETWORK_GAME_PTR)

    if ok and type(net) == "number" and net ~= 0 then
        fn(net + NETWORK_VARIANT_OFFSET)
    end
end

local function mark_network_game_info_dirty()
    local ok, net = pcall(readdword, NETWORK_GAME_PTR)

    if not ok or type(net) ~= "number" or net == 0 then
        return
    end

    local ok_flags, flags = pcall(readword, net + NETWORK_INFO_FLAGS_OFFSET)

    if ok_flags and type(flags) == "number" and flags % 2 == 0 then
        pcall(writeword, net + NETWORK_INFO_FLAGS_OFFSET, flags + 1)
    end

    local ok_mach, machines = pcall(readdword, net)

    if ok_mach and type(machines) == "number" and machines ~= 0 then
        pcall(writebyte, machines + NETWORK_MACHINES_DIRTY_OFFSET, 1)
    end
end

local function read_kind(kind, offset)
    local address = GAMETYPE_BASE + offset

    if kind == "dword" then
        return readdword(address)
    end

    return readbyte(address)
end

local function write_kind(kind, offset, value)
    for_each_variant_base(function(base)
        local address = base + offset

        if kind == "dword" then
            writedword(address, value)
        else
            writebyte(address, value)
        end
    end)
end

local function format_kind(kind, value)
    if kind == "dword" then
        return string.format("0x%X (%d)", value, value)
    end

    return string.format("%d", value)
end

--- Field order is apply order and debug-log order.
--- resolve() returns the value to write, or nil plus a reason.

local FIELDS = {
    race_type = {
        offset = 0x7C,
        kind = "dword",
        resolve = function(value)
            return resolve_enum(RACE_TYPE_VALUES, 0, 2, value)
        end,
    },
    score_limit = {
        offset = 0x58,
        kind = "dword",
        resolve = function(value)
            return resolve_int_range(value, 1, 255)
        end,
    },
    team_scoring = {
        offset = 0x80,
        kind = "dword",
        resolve = function(value)
            return resolve_enum(TEAM_SCORING_VALUES, 0, 2, value)
        end,
    },
    time_limit = {
        offset = 0x78,
        kind = "dword",
        resolve = resolve_seconds_to_ticks,
    },
    respawn_time = {
        offset = 0x48,
        kind = "dword",
        resolve = resolve_seconds_to_ticks,
    },
    vehicle_respawn_time = {
        offset = 0x68,
        kind = "dword",
        resolve = resolve_seconds_to_ticks,
    },
    weapons = {
        offset = 0x5C,
        kind = "byte",
        resolve = function(value)
            return resolve_enum(WEAPON_VALUES, 0, 12, value)
        end,
    },
    shields = {
        offset = 0x38,
        kind = "byte",
        flags_bit = SHIELDS_OFF_BIT,
        -- Config true means shields on, which means the inverted
        -- bit must be 0.
        resolve = function(value)
            if type(value) ~= "boolean" then
                return nil, "must be true or false"
            end

            if value then
                return 0
            end

            return 1
        end,
    },
    indicator = {
        offset = 0x3C,
        kind = "byte",
        resolve = function(value)
            return resolve_enum(INDICATOR_VALUES, 0, 2, value)
        end,
    },
    lives = {
        offset = 0x50,
        kind = "byte",
        resolve = function(value)
            return resolve_int_range(value, 0, 255)
        end,
    },
}

local FIELD_ORDER = {
    "race_type",
    "score_limit",
    "team_scoring",
    "time_limit",
    "respawn_time",
    "vehicle_respawn_time",
    "weapons",
    "shields",
    "indicator",
    "lives",
}

local KNOWN_CONFIG_KEYS = {
    debug_log = true,
}

for i = 1, #FIELD_ORDER do
    KNOWN_CONFIG_KEYS[FIELD_ORDER[i]] = true
end

local function warn_invalid(name, reason)
    hprintf(string.format(
        "[gametype-race] WARNING: %s %s, ignored.",
        name,
        reason
    ))
end

--- Creates a new gametype-race instance. See the file header for
--- config options. config may be nil or {} -- unset fields are not
--- written.
---@param config table|nil
---@return table instance

function GametypeRace.new(config)
    config = config or {}

    local self = setmetatable({}, GametypeRace)

    self.config = config
    self.debug_log = config.debug_log or false

    for key in pairs(config) do
        if not KNOWN_CONFIG_KEYS[key] then
            warn_invalid(tostring(key), "is not a recognized config key")
        end
    end

    -- Set on the first successful field write in _apply.

    self._original_snapshotted = false
    self._original = nil

    return self
end

--- Does the actual work: read-modify-write each configured field,
--- applying only listed fields with a valid resolved value and leaving
--- everything else exactly as-is. Snapshots the pre-write value of each
--- of those fields once so on_script_unload can restore them.

function GametypeRace:_apply()
    if not self._original_snapshotted then
        self._original = {}
        self._original_snapshotted = true
    end

    local wrote = false

    for i = 1, #FIELD_ORDER do
        local name = FIELD_ORDER[i]
        local raw = self.config[name]

        if raw ~= nil then
            local field = FIELDS[name]
            local resolved, err = field.resolve(raw)

            if resolved == nil then
                warn_invalid(name, err)
            else
                local before = read_kind(field.kind, field.offset)
                local new_value = resolved

                if field.flags_bit then
                    new_value = set_byte_bit(
                        before,
                        field.flags_bit,
                        resolved == 1
                    )
                end

                if self._original[name] == nil then
                    self._original[name] = before
                end

                write_kind(field.kind, field.offset, new_value)
                wrote = true

                if self.debug_log then
                    hprintf(string.format(
                        "[gametype-race] %s: %s -> %s",
                        name,
                        format_kind(field.kind, before),
                        format_kind(field.kind, new_value)
                    ))
                end
            end
        end
    end

    if wrote then
        mark_network_game_info_dirty()
    end
end

--- Call from the consuming script's OnScriptLoad. See WHY BOTH HOOKS in
--- the file header -- required alongside on_new_game, not optional.

function GametypeRace:on_script_load()
    self:_apply()
end

--- Call from the consuming script's OnNewGame. See WHY BOTH HOOKS in the
--- file header -- required alongside on_script_load, not optional.
---@param map string

function GametypeRace:on_new_game(map)
    self:_apply()
end

--- Call from the consuming script's OnScriptUnload. Restores each field
--- this instance wrote to the value captured before its first write.
--- No-op if _apply never ran.

function GametypeRace:on_script_unload()
    if not self._original_snapshotted then
        return
    end

    local restored = false

    for i = 1, #FIELD_ORDER do
        local name = FIELD_ORDER[i]
        local original = self._original[name]

        if original ~= nil then
            local field = FIELDS[name]

            write_kind(field.kind, field.offset, original)
            restored = true

            if self.debug_log then
                hprintf(string.format(
                    "[gametype-race] unload restore %s=%s",
                    name,
                    format_kind(field.kind, original)
                ))
            end
        end
    end

    if restored then
        mark_network_game_info_dirty()
    end

    self._original_snapshotted = false
    self._original = nil
end

return GametypeRace
