--[[
    player-spawns.lua - reusable Phasor Race spawn-point relocation module

    Relocates a map's Race-applicable player starting locations to custom
    coordinates. Team assignment is left unchanged; only position and
    facing are modified.

    This has been live-tested on a running server. Unlike the Race
    checkpoint data, player_starting_locations is read directly by the
    engine when spawning a player. There is no runtime copy that needs to
    be rebuilt, so a write here takes effect on the next spawn without
    needing sv_map_reset.

    This is a MODULE, not a Phasor entry-point script. It does not define
    GetRequiredVersion() or the Phasor callbacks itself.

    Example:

        local PlayerSpawns = dofile(
            getprofilepath() .. "scripts\\modules\\player-spawns.lua"
        )

        local player_spawns = PlayerSpawns.new({
            red = {
                {x = 100.5, y = -174.0, z = 0.74, facing = 0},
                {x = 105.3, y = -173.7, z = 0.16, facing = 0},
            },
            blue = {
                {x = 49.6, y = -66.1, z = 0.85, facing = 3.14},
            },
        })

        function GetRequiredVersion()
            return 200
        end

        function OnNewGame(map)
            player_spawns:on_new_game(map)
        end

    No other Phasor hooks are required. See ba-track-1.lua for a
    complete BoardingAction example. There is no per-player state and
    nothing to clean up between rounds.

    CONFIGURATION

    At least one of red/blue must be provided.

      red / blue
        Ordered lists of {x, y, z, facing} to apply to the corresponding
        team's Race-applicable spawn slots.

      mode
        "override" (default) or "append".

        override:
          Fill existing Race-applicable slots first, in scenario/tag
          order. If more points are configured than native Race slots,
          unused type slots can be promoted to Race. If fewer are
          configured, excess native Race slots can be demoted.

        append:
          Leave all existing Race spawn slots untouched. Every configured
          point is added by promoting an unused type slot instead.

          This has less available capacity than override because native
          Race slots are deliberately not used.

      promote_unused_type_slots
        Defaults to true.

        When more spawn points are configured than there are native Race
        slots, look for same-team entries with an unused type slot and
        change that slot to "race".

        Each player starting location has four independent type slots.
        On this map, every entry checked had at least one unused slot, so
        promotion is additive: it does not replace another gametype's
        existing spawn assignment.

        An entry with all four type slots already in use cannot be
        promoted.

      demote_excess_race_slots
        Defaults to true.

        In override mode, native Race slots beyond the configured list are
        changed to type "none".

        This is the same tradeoff used by race-checkpoints.lua when
        demoting excess flags. The original type isn't reconstructed; the
        Race-applicable type is simply cleared. That means a slot with
        broader gametype eligibility can lose those other eligibilities
        too.

        This is acceptable here because the module is intended for Race
        and a real map reload restores the original tag data.

      update_delay_ms
        Defaults to 250ms.

        The write is deferred slightly after OnNewGame. This is mainly for
        consistency with race-checkpoints.lua and to avoid touching the
        tag table immediately at round start.

        Unlike race_globals, player_starting_locations is static scenario
        data and isn't rebuilt by a per-round native builder, so this delay
        has not been shown to be strictly necessary.

      debug_log
        Defaults to false. When enabled, logs every player starting
        location found while scanning the scenario, including entries that
        are not modified.

    CAPACITY

    With promotion enabled, the practical limit for a team is:

        native Race slots
        + same-team entries containing an unused type slot

    If there are not enough eligible slots, the remaining configured
    positions are logged and ignored rather than overwriting an existing
    non-Race type.

    KNOWN ISSUE - FACING

    Position is written and read back correctly, but facing is not
    bit-exact.

    Reading a spawned player's facing back through
    show_player_position.lua-chimera's atan2(fy, fx) conversion produces
    a small difference from the configured value. Observed differences
    are around 0.005-0.01 radians (roughly 0.3-0.5 degrees).

    This is reproducible. The same configured value produces the same
    result, so it isn't measurement noise.

    It also doesn't appear to be simple fixed-step angle quantization.
    Three tested values:

        0.0000 -> 0.0062
        0.6136 -> 0.6222
        2.9825 -> 2.9876

    produce different residuals, rather than one consistent rounding
    step.

    The current hypothesis is that the engine stores or quantizes the
    forward vector components rather than the angle itself. That would
    naturally produce angle-dependent error.

    This hasn't been confirmed. Root-causing it would require either a
    live debugger or a deeper Ghidra/memory-diff investigation and isn't
    worth pursuing at the current magnitude of the error.

    Position x/y/z is not affected.

    MEMORY LAYOUT

    The scenario structure was reconstructed from Invader's published HEK
    tag definitions (src/tag/hek/definition/scenario.json), then
    cross-checked against the already Ghidra-confirmed
    NETGAME_FLAGS_OFFSET = 0x378 from race-checkpoints.lua.

    Computing forward through the 41 preceding fields lands on 0x378 with
    no discrepancy, which gives confidence in
    PLAYER_STARTING_LOCATIONS_OFFSET = 0x354.

    ScenarioPlayerStartingLocation is 0x34 bytes:

      +0x00  position.x       float
      +0x04  position.y       float
      +0x08  position.z       float
      +0x0C  facing           float, radians
      +0x10  team_index        uint16
      +0x12  bsp_index         uint16
      +0x14  type_0            uint16
      +0x16  type_1            uint16
      +0x18  type_2            uint16
      +0x1A  type_3            uint16
      +0x1C  padding

    A spawn is Race-applicable if any of its four type slots contains:

      5  = race
      12 = all games
      13 = all except CTF

    Type 14 ("all except Race and CTF") is deliberately excluded because
    it explicitly does not apply to Race.

    team_index 0/1 correspond to Red/Blue. This matches the HEK
    convention and was also confirmed empirically on Blood Gulch:
    team 0 entries are clustered around Red Base and team 1 around
    Blue Base.
]]

local PlayerSpawns = {}

PlayerSpawns.__index = PlayerSpawns

local PLAYER_STARTING_LOCATIONS_OFFSET = 0x354
local PLAYER_STARTING_LOCATION_SIZE = 0x34
local TEAM_INDEX_OFFSET = 0x10

local TYPE_OFFSETS = {
    0x14,
    0x16,
    0x18,
    0x1A,
}

local RACE_APPLICABLE_TYPES = {
    [5] = true,
    [12] = true,
    [13] = true,
}

local TEAM_INDEX_RED = 0
local TEAM_INDEX_BLUE = 1

local DEFAULT_UPDATE_DELAY_MS = 250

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

local next_instance_id = 0

-- Create a player-spawns instance.
function PlayerSpawns.new(config)

    assert(
        config and (config.red or config.blue),
        "PlayerSpawns.new requires config.red and/or config.blue (a non-empty list)"
    )

    next_instance_id = next_instance_id + 1

    local self = setmetatable({}, PlayerSpawns)

    self.red = config.red or {}
    self.blue = config.blue or {}

    self.mode = config.mode or "override"

    assert(
        self.mode == "override" or self.mode == "append",
        "PlayerSpawns.new: mode must be \"override\" or \"append\", got "
            .. tostring(self.mode)
    )

    self.promote_unused_type_slots =
        config.promote_unused_type_slots ~= false

    self.demote_excess_race_slots =
        config.demote_excess_race_slots ~= false

    self.update_delay_ms =
        config.update_delay_ms or DEFAULT_UPDATE_DELAY_MS

    self.debug_log = config.debug_log or false

    self._deferred_update_fn = string.format(
        "__Spawns_%d_DeferredUpdate",
        next_instance_id
    )

    _G[self._deferred_update_fn] = function()
        return self:_deferred_apply()
    end

    return self

end

-- Write a spawn position and facing.
local function write_point(entry, point)

    writefloat(entry, point.x)
    writefloat(entry + 0x4, point.y)
    writefloat(entry + 0x8, point.z)
    writefloat(entry + 0xC, point.facing or 0.0)

end

-- Find a type slot that already makes this entry Race-applicable.
local function find_race_type_offset(entry)

    for _, off in ipairs(TYPE_OFFSETS) do

        if RACE_APPLICABLE_TYPES[readword(entry + off)] then

            return off

        end

    end

end

-- Find an unused type slot that can be promoted to Race.
local function find_empty_type_offset(entry)

    for _, off in ipairs(TYPE_OFFSETS) do

        if readword(entry + off) == 0 then

            return off

        end

    end

end

-- Scan the scenario's player starting locations and apply the configured
-- spawn positions.
--
-- Native Race slots are used first in override mode. Additional positions
-- are added through unused type slots rather than replacing an existing
-- gametype assignment.
function PlayerSpawns:_apply()

    local scenario = get_scenario_tag_data()

    if not scenario or scenario == 0 then

        hprintf("[player-spawns] Scenario tag data was not found.")

        return

    end

    local count = readdword(
        scenario + PLAYER_STARTING_LOCATIONS_OFFSET
    )

    local entries = readdword(
        scenario + PLAYER_STARTING_LOCATIONS_OFFSET + 4
    )

    if count == 0 or entries == 0 then

        hprintf("[player-spawns] Scenario has no player starting locations.")

        return

    end

    local team_config = {
        [TEAM_INDEX_RED] = self.red,
        [TEAM_INDEX_BLUE] = self.blue,
    }

    local race_slots = {
        [TEAM_INDEX_RED] = {},
        [TEAM_INDEX_BLUE] = {},
    }

    local promotable_slots = {
        [TEAM_INDEX_RED] = {},
        [TEAM_INDEX_BLUE] = {},
    }

    for index = 0, count - 1 do

        local entry =
            entries + index * PLAYER_STARTING_LOCATION_SIZE

        local team = readword(entry + TEAM_INDEX_OFFSET)
        local race_offset = find_race_type_offset(entry)

        if self.debug_log then

            hprintf(string.format(
                "[PLAYER-SPAWNS] #%d team=%d pos=(%.3f, %.3f, %.3f) race_applicable=%s",
                index,
                team,
                readfloat(entry),
                readfloat(entry + 0x4),
                readfloat(entry + 0x8),
                tostring(race_offset ~= nil)
            ))

        end

        if team_config[team] then

            if race_offset then

                race_slots[team][#race_slots[team] + 1] = entry

            else

                local empty_offset = find_empty_type_offset(entry)

                if empty_offset then

                    promotable_slots[team][#promotable_slots[team] + 1] = {
                        entry = entry,
                        empty_offset = empty_offset,
                    }

                end

            end

        end

    end

    for team, name in pairs({
        [TEAM_INDEX_RED] = "red",
        [TEAM_INDEX_BLUE] = "blue",
    }) do

        local configured = team_config[team]
        local native = race_slots[team]

        local applied = 0
        local native_used = 0
        local promoted = 0
        local demoted = 0

        if self.mode == "append" then

            -- Native Race slots are deliberately left untouched.
            if self.promote_unused_type_slots then

                local candidates = promotable_slots[team]

                for i = 1, math.min(#configured, #candidates) do

                    local candidate = candidates[i]

                    writeword(
                        candidate.entry + candidate.empty_offset,
                        5
                    )

                    write_point(candidate.entry, configured[i])

                    promoted = promoted + 1
                    applied = applied + 1

                end

            end

        else

            -- Fill native Race slots first, in tag order.
            native_used = math.min(#configured, #native)

            for i = 1, native_used do

                write_point(native[i], configured[i])

                applied = applied + 1

            end

            if self.promote_unused_type_slots and #configured > #native then

                local shortfall = #configured - #native
                local candidates = promotable_slots[team]

                for i = 1, math.min(shortfall, #candidates) do

                    local candidate = candidates[i]

                    writeword(
                        candidate.entry + candidate.empty_offset,
                        5
                    )

                    write_point(
                        candidate.entry,
                        configured[#native + i]
                    )

                    promoted = promoted + 1
                    applied = applied + 1

                end

            end

            if self.demote_excess_race_slots and #native > #configured then

                for i = #configured + 1, #native do

                    local race_offset = find_race_type_offset(native[i])

                    if race_offset then

                        writeword(native[i] + race_offset, 0)

                        demoted = demoted + 1

                    end

                end

            end

        end

        local left_at_original =
            #native - native_used - demoted

        local ignored =
            #configured - applied

        hprintf(string.format(
            "[player-spawns] %s (%s): applied %d/%d configured point(s) (%d to native slots, %d newly promoted)."
                .. (demoted > 0
                    and string.format(
                        " %d excess native slot(s) demoted.",
                        demoted
                    )
                    or "")
                .. (left_at_original > 0
                    and string.format(
                        " %d native slot(s) left at original position.",
                        left_at_original
                    )
                    or "")
                .. (ignored > 0
                    and string.format(
                        " %d configured point(s) had no slot available, ignored.",
                        ignored
                    )
                    or ""),
            name,
            self.mode,
            applied,
            #configured,
            native_used,
            promoted
        ))

    end

end

-- Apply the relocation once the deferred timer fires.
function PlayerSpawns:_deferred_apply()

    self:_apply()

    return false

end

-- Called from the consuming script's OnNewGame.
--
-- The write is deferred slightly rather than being performed directly in
-- the callback.
function PlayerSpawns:on_new_game(map)

    registertimer(
        self.update_delay_ms,
        self._deferred_update_fn
    )

end

return PlayerSpawns
