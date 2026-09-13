--[[
    gametype-vehicles.lua - reusable Phasor Race vehicle type/count module

    Sets the loaded gametype variant's per-vehicle-type spawn counts
    during Race, per team.

    This is a different mechanism from vehicle-spawns.lua.

    vehicle-spawns.lua edits the scenario tag's vehicle placements. Race
    does not use a placement's stored type when deciding what to spawn.
    The loaded game variant's per-type count table is what actually
    governs which vehicle types appear, and how many.

    vehicle-spawns.lua remains useful for relocating existing placements.
    This module is for type and quantity control.

    This is a MODULE, not a standalone Phasor script. It does not
    define GetRequiredVersion() or OnScriptLoad(), so Phasor will not
    load it directly.

    HOW TO IMPORT
    =============

        local GametypeVehicles = dofile(
            getprofilepath() .. "scripts\\modules\\gametype-vehicles.lua"
        )

        local gametype_vehicles = GametypeVehicles.new({
            red = {warthog = 5, ghost = 1},
            blue = {warthog = 5, ghost = 1},
        })

        function GetRequiredVersion() return 200 end
        function OnScriptLoad(processId, game, persistent)
            gametype_vehicles:on_script_load()
        end
        function OnNewGame(map)
            gametype_vehicles:on_new_game(map)
        end
        function OnScriptUnload()
            gametype_vehicles:on_script_unload()
        end

    Both OnScriptLoad and OnNewGame are required. See WHY BOTH HOOKS
    below. OnScriptUnload restores the pre-module snapshot of both team
    count dwords.

    CONFIGURATION
    =============

    At least one of red/blue must be provided.

      red / blue
        Tables of vehicle_type = count pairs for that team.

        Valid keys:

          warthog, ghost, tank, rocket_warthog, banshee, turret

        Count must be an integer from 0 to 7. That is the field's 3-bit
        ceiling and matches the variant editor's own UI cap.

        Omit a vehicle type entirely to leave its current count
        untouched. This module always does a read-modify-write rather
        than overwriting the whole dword.

        An unknown key or an out-of-range count is logged and that
        single entry is ignored. Every other entry still applies.

      debug_log = false
        Logs each apply as:

          red: 0x<before> -> 0x<after> | blue: 0x<before> -> 0x<after>


    WHY BOTH HOOKS
    ==============

    The loaded game variant is already in memory by the time
    OnScriptLoad fires, and Race may consult it very early in round
    setup.

    OnNewGame alone leaves the wrong count in memory after a mid-round
    script reload until the next round starts.

    OnScriptLoad alone would not re-assert the value on every later
    round.

    Calling apply from both hooks covers both cases. The write is
    cheap and idempotent.


    MEMORY LAYOUT
    =============

    GAMETYPE_BASE (0x671340) is the loaded game variant on the retail
    PC dedicated server (haloded.exe). It was identified by matching
    several fields at once (variant name, gametype enum, HUD indicator,
    score limit) and has been stable across server restarts.

    Community CE offset lists often use 0x5F5498 for the same conceptual
    structure. That is a different binary and is not used here.

    Per-team vehicle counts live at:

      +0x60  red
      +0x64  blue

    Each dword contains packed 3-bit counts, LSB first:

      bits 0-3    unknown (4 bits wide, constant value 8 so far)
      bits 4-6    warthog
      bits 7-9    ghost
      bits 10-12  tank
      bits 13-15  rocket_warthog
      bits 16-18  banshee
      bits 19-21  turret

    Bits 0-3 are never written. They are preserved by the
    read-modify-write on every apply.

    Direct writedword of a computed value has been live-tested: the
    following round spawned the requested counts with no variant file
    edit and no server restart.

    See scripts/modules/wip/VEHICLE_SPAWNS_PLAN.md for the investigation
    that led here.


    CAVEATS
    =======

    Mostly tested with matching red and blue values. Asymmetric configs
    use separate dwords, so they are expected to work, but they have
    not been the main test case.

    The meaning of bits 0-3 is unknown. Leaving them untouched is
    enough for correctness.

    This is retail Halo PC only. Do not assume GAMETYPE_BASE applies
    unmodified to a Halo CE server.

    A mid-round apply rewrites counts in memory but does not despawn
    vehicles that are already in the world.

    on_script_unload restores the snapshot taken before this instance's
    first write. Vehicles already spawned stay until a native round
    reset.
]]

local GametypeVehicles = {}

GametypeVehicles.__index = GametypeVehicles

local GAMETYPE_BASE = 0x671340
local RED_VEHICLES_OFFSET = 0x60
local BLUE_VEHICLES_OFFSET = 0x64

-- Each vehicle type is a packed 3-bit field. See the file header.

local VEHICLE_TYPE_FIELDS = {
    warthog = {shift = 4, width = 3},
    ghost = {shift = 7, width = 3},
    tank = {shift = 10, width = 3},
    rocket_warthog = {shift = 13, width = 3},
    banshee = {shift = 16, width = 3},
    turret = {shift = 19, width = 3},
}

-- 3-bit field ceiling. Matches the variant editor's own UI cap.

local MAX_COUNT = 7

-- Clear and set a contiguous bit field, preserving every other bit.
-- Implemented with arithmetic because bitwise operators are not
-- available in this Lua environment.

local function set_bit_field(current, shift, width, value)
    local shift_size = 2 ^ shift
    local field_size = 2 ^ width
    local low = current % shift_size
    local high = math.floor(current / (shift_size * field_size)) * (shift_size * field_size)

    return low + (value % field_size) * shift_size + high
end

-- Always print invalid config entries, not only when debug_log is on.

local function warn_invalid_entry(team_name, vehicle_type, reason)
    hprintf(string.format(
        "[gametype-vehicles] WARNING: %s.%s %s, ignored.",
        team_name,
        tostring(vehicle_type),
        reason
    ))
end

-- Apply one team's configured counts onto the current dword.

local function apply_team_counts(current, counts, team_name)
    local new_value = current

    for vehicle_type, count in pairs(counts) do
        local field = VEHICLE_TYPE_FIELDS[vehicle_type]

        if not field then
            warn_invalid_entry(
                team_name,
                vehicle_type,
                "is not a recognized vehicle_type"
            )

        elseif type(count) ~= "number"
            or count ~= math.floor(count)
            or count < 0
            or count > MAX_COUNT then

            warn_invalid_entry(
                team_name,
                vehicle_type,
                string.format(
                    "count %s is not an integer in range 0-%d",
                    tostring(count),
                    MAX_COUNT
                )
            )

        else
            new_value = set_bit_field(
                new_value,
                field.shift,
                field.width,
                count
            )
        end
    end

    return new_value
end

-- Create a gametype-vehicles instance.

function GametypeVehicles.new(config)
    assert(
        config and (config.red or config.blue),
        "GametypeVehicles.new requires config.red and/or config.blue (a table of vehicle_type = count)"
    )

    local self = setmetatable({}, GametypeVehicles)

    self.red = config.red or {}
    self.blue = config.blue or {}
    self.debug_log = config.debug_log or false

    -- Set on the first successful read in _apply, restored on unload.

    self._original_snapshotted = false
    self._original_red = nil
    self._original_blue = nil

    return self
end

-- Read-modify-write both team count dwords.
--
-- Only the configured vehicle types are changed. Everything else,
-- including bits 0-3, is left as-is. The pre-write dwords are
-- snapshotted once so on_script_unload can restore them.

function GametypeVehicles:_apply()
    local before_red = readdword(GAMETYPE_BASE + RED_VEHICLES_OFFSET)
    local before_blue = readdword(GAMETYPE_BASE + BLUE_VEHICLES_OFFSET)

    if not self._original_snapshotted then
        self._original_red = before_red
        self._original_blue = before_blue
        self._original_snapshotted = true
    end

    local new_red = apply_team_counts(before_red, self.red, "red")
    local new_blue = apply_team_counts(before_blue, self.blue, "blue")

    writedword(GAMETYPE_BASE + RED_VEHICLES_OFFSET, new_red)
    writedword(GAMETYPE_BASE + BLUE_VEHICLES_OFFSET, new_blue)

    if self.debug_log then
        hprintf(string.format(
            "[gametype-vehicles] red: 0x%X -> 0x%X | blue: 0x%X -> 0x%X",
            before_red,
            new_red,
            before_blue,
            new_blue
        ))
    end
end

-- Called from the consuming script's OnScriptLoad.
-- Required alongside on_new_game. See WHY BOTH HOOKS in the file header.

function GametypeVehicles:on_script_load()
    self:_apply()
end

-- Called from the consuming script's OnNewGame.
-- Required alongside on_script_load. See WHY BOTH HOOKS in the file header.

function GametypeVehicles:on_new_game(map)
    self:_apply()
end

-- Called from the consuming script's OnScriptUnload.
--
-- Restores both team vehicle-count dwords to the values captured before
-- this instance's first write. No-op if _apply never ran.

function GametypeVehicles:on_script_unload()
    if not self._original_snapshotted then
        return
    end

    writedword(GAMETYPE_BASE + RED_VEHICLES_OFFSET, self._original_red)
    writedword(GAMETYPE_BASE + BLUE_VEHICLES_OFFSET, self._original_blue)

    if self.debug_log then
        hprintf(string.format(
            "[gametype-vehicles] unload restore red=0x%X blue=0x%X",
            self._original_red,
            self._original_blue
        ))
    end

    self._original_snapshotted = false
    self._original_red = nil
    self._original_blue = nil
end

return GametypeVehicles
