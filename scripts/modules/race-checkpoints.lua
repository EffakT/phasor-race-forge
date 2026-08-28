--[[
    race-checkpoints.lua - reusable Phasor Race checkpoint module

    Handles the track itself: relocating, adding, and removing Race
    gametype checkpoints, and spawning the health-pack markers used
    to show them.

    Announcements and per-player checkpoint progress are separate
    modules. A map script can combine whichever pieces it needs.

    This is a MODULE, not a standalone Phasor script. It does not
    define GetRequiredVersion() or OnScriptLoad(), so Phasor will not
    load it directly.

    HOW TO IMPORT
    =============

    Phasor exposes the normal Lua libraries to each script, so dofile()
    and loadfile() work normally. Use getprofilepath() to build the
    path from the server's base directory rather than relying on the
    process's current working directory:

        local RaceCheckpoints = dofile(
            getprofilepath() .. "scripts\\modules\\race-checkpoints.lua"
        )

        local track = RaceCheckpoints.new({
            nav_points = {
                {name = "First checkpoint",  x = 0,  y = 0, z = 0},
                {name = "Second checkpoint", x = 10, y = 0, z = 0},
            },
        })

        function GetRequiredVersion() return 200 end
        function OnScriptLoad(processId, game, persistent)
            track:on_script_load()
        end
        function OnScriptUnload()
            track:on_script_unload()
        end
        function OnNewGame(map)
            track:on_new_game(map)
        end
        function OnServerChat(player, chat_type, message)
            return track:on_server_chat(player, chat_type, message)
        end

    OnGameEnd, OnPlayerJoin, and OnPlayerLeave are not needed. This
    module has no round-scoped player state, and the health-pack timer
    runs for the lifetime of the script.

    OnServerChat is only needed when navs_chat_command is configured.

    See bg-track-1.lua for a complete Blood Gulch configuration.

    Each Phasor script has its own Lua state, so separate map scripts
    cannot interfere with this module's globals. Multiple
    RaceCheckpoints instances can also be created within one script.
    Timer callbacks use unique global function names so each instance
    has its own timer trampoline.


    CONFIGURATION
    =============

    Required:

      nav_points
        Ordered list of {name, x, y, z} checkpoints. This also
        determines how many checkpoints the track requests.

    Optional:

      promote_spare_flags = true
        Allows additional checkpoints to be created by repurposing
        safe non-Race netgame flags.

      demote_excess_real_flags = true
        If the map has more native Race flags than the track needs,
        the unused ones are changed to a non-Race type.

      safe_spare_flag_types = {[0]=true,[1]=true,[2]=true,[8]=true}
        Netgame flag types considered safe to repurpose. Do not expand
        this list without checking what the flag type does on the map.

      max_total_checkpoints = 32
        Maximum number of configured nav_points processed by this module.

      max_checkpoint_index = 32
        Maximum checkpoint_index supported by the engine. This is
        separate from max_total_checkpoints because it is an engine
        limitation, not a track setting.

      health_pack_tag_class = "eqip"
      health_pack_tag_name = "powerups\\health pack"
        Tag used for the checkpoint markers.

      health_pack_spacing = 0.35
        Spacing between health packs when a checkpoint has more than one.

      health_pack_poll_interval_ms = 2000
        How often missing health packs are checked and respawned.

      race_checkpoint_update_delay_ms = 250
        Delay before changing the checkpoint data. The native Race
        checkpoint builder has to run first.

      race_reset_cooldown_ms = 5000
        Minimum time between module-triggered map resets.

      navs_chat_command = nil
        Optional chat command for listing the configured nav points.

      navs_page_size = 10
        Number of nav points shown per page.

      debug_flagidx = false
        Enables detailed logging of scenario Race flag indices.


    PUBLIC ACCESSORS
    =================

      track:checkpoint_name(checkpoint_index)

        Returns the configured nav-point name for an engine
        checkpoint_index, or nil if that index is not currently mapped.

      track:first_checkpoint_name()

        Returns the name of nav_points[1]. Used by the checkpoint-progress
        module when it needs to describe the next checkpoint after a lap.


    HOW RACE CHECKPOINTS WORK
    =========================

    The important part of this module comes from the native checkpoint
    builder found in Ghidra at FUN_0048d4b0.

    Each scenario netgame flag contains:

      +0x10  flag type
      +0x12  checkpoint_index

    For Race flags, the engine uses checkpoint_index as the bit position
    in race_globals and as the index into race_locations.

    checkpoint_index is therefore the actual link between the scenario
    flag and the runtime checkpoint slot.

    The engine does not assign checkpoints from tag iteration order, and
    there is no need to match them by position.

    max_checkpoint_index is the engine's checkpoint bitmask limit.


    UPDATE PROCESS
    ==============

    OnNewGame:

      1. Find the scenario tag and its netgame flags.

      2. Find the existing Race flags and record their checkpoint_index
         values.

      3. Find spare flags whose types are explicitly considered safe.

      4. Promote spare flags when more checkpoints are requested than
         the map originally contains.

      5. Sort the original Race flags by checkpoint_index so they are
         assigned to nav_points in the same order the engine uses.

      6. Demote unused native Race flags when the track requests fewer
         checkpoints than the map contains.

      7. Write each checkpoint position into both the scenario flag and
         race_locations.

      8. Spawn the health-pack markers.

    If there are not enough safe spare flags to represent every requested
    checkpoint, the remaining checkpoints are written to race_locations
    only. These are useful for testing and visualization, but they do not
    have a corresponding scenario Race flag and cannot be made into
    normal engine checkpoints by this module.


    WHY THE MAP IS RESET
    ====================

    The native Race checkpoint list is built before OnNewGame runs.

    Phasor therefore cannot simply change the scenario flags and expect
    the engine to immediately rebuild its runtime checkpoint list.

    The module waits 250ms, changes the checkpoint data, then runs:

        sv_map_reset

    The reset causes the native checkpoint builder to run again against
    the modified scenario data.

    This makes newly promoted checkpoints usable in the same round.

    The update is deliberately idempotent because OnNewGame runs again
    after the reset. A cooldown prevents the module from repeatedly
    resetting the map.


    SAFE SPARE FLAG TYPES
    =====================

    The default allowlist is:

      0 = CTF flag
      1 = CTF vehicle
      2 = Oddball spawn
      8 = KOTH hill

    These are treated as dormant while the server is running Race.

    Type 4 (Race vehicle) is deliberately excluded because Race itself
    uses it.

    Types 6 and 7 (teleport from/to) are also excluded. They are not
    limited to another gametype and can be active during Race.
    Repurposing one can therefore break map traversal.

    This allowlist is intentionally conservative. A flag type should
    only be added after its runtime use has been verified.


    HEALTH PACKS
    ============

    Health packs are used as visible checkpoint markers.

    A checkpoint with N packs gets N packs arranged around its center
    in a compact grid. This avoids turning a large checkpoint into a
    long line of objects.

    Packs are ground-clamped with a short vertical probe before spawning.
    The probe is deliberately small so roof geometry does not get
    selected when a checkpoint is placed near a covered entrance.

    Health packs are destroyed when picked up, so a timer checks for
    missing objects and recreates them.

    The timer runs across round boundaries. Its callback is wrapped in
    pcall because object and tag IDs can briefly become invalid while
    the engine is rebuilding the map. An error here must never escape
    the callback.


    NAV LIST
    ========

    navs_chat_command is deliberately opt-in.

    When enabled, the command lists the configured nav_points by number
    and name, with pagination. It is handled here so the checkpoint
    configuration remains the single source of truth for the list.
]]

local RaceCheckpoints = {}

RaceCheckpoints.__index = RaceCheckpoints

-- Halo CE dedicated-server binary constants.
-- These describe the compiled engine layout, not a particular map.

local DEFAULT_RACE_GLOBALS_ADDRESS = 0x639FA0
local DEFAULT_RACE_LOCATIONS = 0x670F40
local DEFAULT_NETGAME_FLAGS_OFFSET = 0x378
local DEFAULT_NETGAME_FLAG_SIZE = 0x94
local DEFAULT_RACE_FLAG_TYPE = 3
local DEFAULT_CHECKPOINT_INDEX_OFFSET = 0x12
local DEFAULT_MAX_CHECKPOINT_INDEX = 0x20
local DEFAULT_DEMOTED_FLAG_TYPE = 0

-- Maximum number of nav_points this module will process.
-- This is a track/configuration limit, separate from the engine's
-- checkpoint_index limit above.

local DEFAULT_MAX_TOTAL_CHECKPOINTS = 32

-- Scenario netgame flag types that can safely be used as spare flags.
-- Keep this list conservative. Some non-Race flag types are still
-- active during Race and must not be repurposed.

local DEFAULT_SAFE_SPARE_FLAG_TYPES = {[0] = true, [1] = true, [2] = true, [8] = true}

local DEFAULT_HEALTH_PACK_TAG_CLASS = "eqip"
local DEFAULT_HEALTH_PACK_TAG_NAME = "powerups\\health pack"
local DEFAULT_HEALTH_PACK_SPACING = 0.35
local DEFAULT_HEALTH_PACK_POLL_INTERVAL_MS = 2000
local DEFAULT_RACE_CHECKPOINT_UPDATE_DELAY_MS = 250
local DEFAULT_RACE_RESET_COOLDOWN_MS = 5000
local DEFAULT_NAVS_PAGE_SIZE = 10

-- Keep the ground probe short. A larger probe can hit roofs above
-- covered entrances instead of the floor where the marker should be placed.

local GROUND_PROBE_ABOVE = 1.0
local GROUND_PROBE_BELOW = 1.0
local GROUND_CLEARANCE = 0.05

-- Bitwise AND, reimplemented because bit operators are not available
-- in this Lua environment.

local function bit_band(a, b)
    local result, bit_value = 0, 1

    while a > 0 and b > 0 do
        if a % 2 == 1 and b % 2 == 1 then
            result = result + bit_value
        end

        a = math.floor(a / 2)
        b = math.floor(b / 2)
        bit_value = bit_value * 2
    end

    return result
end

-- Counts the checkpoints represented by race_globals.
-- The engine uses the number of set bits plus one.

local function checkpoint_count(mask)
    local count = 0

    while mask ~= 0 do
        mask = bit_band(mask, mask - 1)
        count = count + 1
    end

    return count + 1
end

-- Move a marker onto the BSP surface directly below it.
-- If nothing is hit, leave the requested z unchanged.

local function clamp_above_ground(x, y, z)
    local ok, hit, _, _, ground_z = pcall(
        halointersect,
        GROUND_PROBE_ABOVE + GROUND_PROBE_BELOW,
        x, y, z + GROUND_PROBE_ABOVE,
        0, 0, -1
    )

    if ok and hit and ground_z and ground_z > z then
        return ground_z + GROUND_CLEARANCE
    end

    return z
end

-- Return the offset of a health pack within the checkpoint grid.

local function grid_offset(pack_number, total, spacing)
    local grid_width = math.ceil(math.sqrt(total))
    local grid_height = math.ceil(total / grid_width)

    local col = (pack_number - 1) % grid_width
    local row = math.floor((pack_number - 1) / grid_width)

    return (col - (grid_width - 1) / 2) * spacing,
           (row - (grid_height - 1) / 2) * spacing
end

-- Trim leading and trailing whitespace.

local function trim(s)
    return s:match("^%s*(.-)%s*$")
end

-- Find the scenario tag and return its tag-data address.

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

-- Copy a table instead of keeping a reference to the caller's table.

local function default_table(value, default)
    if value == nil then
        value = default
    end

    local copy = {}

    for k, v in pairs(value) do
        copy[k] = v
    end

    return copy
end

local next_instance_id = 0

-- Create a new Race checkpoint track instance.

function RaceCheckpoints.new(config)

    assert(config and config.nav_points and #config.nav_points > 0,
        "RaceCheckpoints.new requires config.nav_points (a non-empty list)")

    next_instance_id = next_instance_id + 1

    local self = setmetatable({}, RaceCheckpoints)

    self.nav_points = config.nav_points
    self.promote_spare_flags = (config.promote_spare_flags ~= false)
    self.demote_excess_real_flags = (config.demote_excess_real_flags ~= false)
    self.safe_spare_flag_types = default_table(config.safe_spare_flag_types, DEFAULT_SAFE_SPARE_FLAG_TYPES)
    self.max_total_checkpoints = config.max_total_checkpoints or DEFAULT_MAX_TOTAL_CHECKPOINTS
    self.max_checkpoint_index = config.max_checkpoint_index or DEFAULT_MAX_CHECKPOINT_INDEX
    self.health_pack_tag_class = config.health_pack_tag_class or DEFAULT_HEALTH_PACK_TAG_CLASS
    self.health_pack_tag_name = config.health_pack_tag_name or DEFAULT_HEALTH_PACK_TAG_NAME
    self.health_pack_spacing = config.health_pack_spacing or DEFAULT_HEALTH_PACK_SPACING
    self.health_pack_poll_interval_ms = config.health_pack_poll_interval_ms or DEFAULT_HEALTH_PACK_POLL_INTERVAL_MS

    self.race_checkpoint_update_delay_ms =
        config.race_checkpoint_update_delay_ms or DEFAULT_RACE_CHECKPOINT_UPDATE_DELAY_MS

    self.race_reset_cooldown_ms =
        config.race_reset_cooldown_ms or DEFAULT_RACE_RESET_COOLDOWN_MS

    self.navs_chat_command = config.navs_chat_command
    self.navs_page_size = config.navs_page_size or DEFAULT_NAVS_PAGE_SIZE
    self.debug_flagidx = config.debug_flagidx or false

    self.race_globals_address = config.race_globals_address or DEFAULT_RACE_GLOBALS_ADDRESS
    self.race_locations = config.race_locations or DEFAULT_RACE_LOCATIONS
    self.netgame_flags_offset = config.netgame_flags_offset or DEFAULT_NETGAME_FLAGS_OFFSET
    self.netgame_flag_size = config.netgame_flag_size or DEFAULT_NETGAME_FLAG_SIZE
    self.race_flag_type = config.race_flag_type or DEFAULT_RACE_FLAG_TYPE
    self.checkpoint_index_offset = config.checkpoint_index_offset or DEFAULT_CHECKPOINT_INDEX_OFFSET
    self.demoted_flag_type = config.demoted_flag_type or DEFAULT_DEMOTED_FLAG_TYPE

    self.original_nav_points = {}
    self.health_pack_objects = {}
    self.health_pack_timer_id = nil
    self.health_pack_tag_id = nil
    self.checkpoint_index_to_nav_index = {}
    self.last_self_triggered_reset_tick = nil

    -- registertimer/removetimer identify callbacks by global function name,
    -- so each instance gets its own trampoline.

    local id = next_instance_id

    self._health_pack_timer_fn =
        string.format("__RaceCheckpoints_%d_HealthPackTimer", id)

    self._deferred_update_fn =
        string.format("__RaceCheckpoints_%d_DeferredUpdate", id)

    _G[self._health_pack_timer_fn] =
        function()
            return self:_respawn_missing_health_packs()
        end

    _G[self._deferred_update_fn] =
        function()
            return self:_deferred_update_race_checkpoints()
        end

    return self
end

-- Translate an engine checkpoint_index to the configured nav point name.

function RaceCheckpoints:checkpoint_name(checkpoint_index)

    local nav_index = self.checkpoint_index_to_nav_index[checkpoint_index]
    local point = nav_index and self.nav_points[nav_index]

    return point and point.name
end

-- Return the first configured checkpoint name.

function RaceCheckpoints:first_checkpoint_name()

    local point = self.nav_points[1]

    return point and point.name
end

-- Spawn one health pack at the requested position.

function RaceCheckpoints:_spawn_health_pack(x, y, z)

    if not self.health_pack_tag_id then
        return nil
    end

    z = clamp_above_ground(x, y, z)

    -- createobject takes a tag id. It can raise an error if the tag id
    -- becomes stale during a map transition, so guard the call.

    local ok, id = pcall(
        createobject,
        self.health_pack_tag_id,
        0,
        nil,
        false,
        x,
        y,
        z
    )

    if not ok then
        return nil
    end

    return id
end

-- Find the scenario's existing Race flags and safe spare flags.

function RaceCheckpoints:_get_race_flag_addresses()

    local scenario = get_scenario_tag_data()

    if not scenario or scenario == 0 then
        return nil, "Scenario tag data was not found."
    end

    local flags_count = readdword(scenario + self.netgame_flags_offset)
    local flags = readdword(scenario + self.netgame_flags_offset + 4)

    if flags_count == 0 or flags == 0 then
        return nil, "Scenario has no netgame flags."
    end

    local race_flags = {}
    local spare_flags = {}
    local used_checkpoint_indices = {}

    -- Keep a count of every non-Race flag type so the log shows which
    -- types exist on the map and which ones are eligible for promotion.

    local other_type_counts = {}

    for index = 0, flags_count - 1 do

        local flag = flags + index * self.netgame_flag_size
        local flag_type = readword(flag + 0x10)

        if flag_type == self.race_flag_type then

            race_flags[#race_flags + 1] = flag

            -- +0x12 is the actual link between this scenario flag and
            -- its runtime checkpoint slot.

            local checkpoint_index =
                readword(flag + self.checkpoint_index_offset)

            used_checkpoint_indices[checkpoint_index] = true

            if self.debug_flagidx then
                hprintf(string.format(
                    "[FLAGIDX] race flag #%d = tag index %d, addr=0x%X, checkpoint_index=%d",
                    #race_flags,
                    index,
                    flag,
                    checkpoint_index
                ))
            end

        else

            other_type_counts[flag_type] =
                (other_type_counts[flag_type] or 0) + 1

            if self.safe_spare_flag_types[flag_type] then
                spare_flags[#spare_flags + 1] = flag
            end
        end
    end

    for flag_type, count in pairs(other_type_counts) do
        hprintf(string.format(
            "[FLAGTYPES] %d non-race netgame flag(s) of type %d (%s).",
            count,
            flag_type,
            self.safe_spare_flag_types[flag_type]
                and "safe, spare-eligible"
                or "excluded, not spare-eligible"
        ))
    end

    return race_flags, spare_flags, used_checkpoint_indices
end

-- Update the scenario flags and runtime Race checkpoint locations.

function RaceCheckpoints:_update_race_checkpoints()

    local original_mask = readdword(self.race_globals_address)

    hprintf(string.format(
        "[DEBUG] race_globals @ 0x%X = mask 0x%X",
        self.race_globals_address,
        original_mask
    ))

    local runtime_count = checkpoint_count(original_mask)

    local race_flags, spare_flags, used_checkpoint_indices =
        self:_get_race_flag_addresses()

    if not race_flags then
        return false, spare_flags
    end

    self.checkpoint_index_to_nav_index = {}

    -- Existing Race flags are used first. Safe spare flags are promoted
    -- only when more checkpoints are requested than the map already has.

    local total_count =
        math.min(#self.nav_points, self.max_total_checkpoints)

    local original_race_flag_count = #race_flags

    local original_flags = {}

    for i = 1, original_race_flag_count do
        original_flags[i] = race_flags[i]
    end

    if self.promote_spare_flags then

        local needed =
            math.max(0, total_count - original_race_flag_count)

        local promote_count =
            math.min(needed, #spare_flags)

        local next_free_index = 0

        -- Find a checkpoint_index not already used by an existing
        -- Race flag.

        local function take_free_checkpoint_index()

            while used_checkpoint_indices[next_free_index] do
                next_free_index = next_free_index + 1
            end

            if next_free_index >= self.max_checkpoint_index then
                return nil
            end

            used_checkpoint_indices[next_free_index] = true

            return next_free_index
        end

        for i = 1, promote_count do

            local flag = spare_flags[i]
            local checkpoint_index = take_free_checkpoint_index()

            if not checkpoint_index then
                hprintf(string.format(
                    "[PROMOTE] spare flag %d: no free checkpoint index left (max %d).",
                    i,
                    self.max_checkpoint_index
                ))

                break
            end

            local original_type = readword(flag + 0x10)
            local original_index =
                readword(flag + self.checkpoint_index_offset)

            writeword(flag + 0x10, self.race_flag_type)
            writeword(flag + self.checkpoint_index_offset, checkpoint_index)

            race_flags[#race_flags + 1] = flag

            hprintf(string.format(
                "[PROMOTE] spare flag %d (was type %d, index %d) promoted to race flag %d with checkpoint_index=%d.",
                i,
                original_type,
                original_index,
                #race_flags,
                checkpoint_index
            ))
        end
    end

    -- Existing flags are authoritative up to the number of checkpoints
    -- the track wants and the engine actually reported.

    local original_real_count =
        math.min(
            #self.nav_points,
            original_race_flag_count,
            runtime_count
        )

    local promoted_count =
        #race_flags - original_race_flag_count

    local real_count =
        original_real_count + promoted_count

    -- The engine uses checkpoint_index to associate a flag with its
    -- runtime slot, so order the original flags by that field.

    table.sort(original_flags, function(a, b)

        local ia = readword(a + self.checkpoint_index_offset)
        local ib = readword(b + self.checkpoint_index_offset)

        if ia == ib then
            return a < b
        end

        return ia < ib
    end)

    local ordered_flags = {}

    for i = 1, original_real_count do
        ordered_flags[i] = original_flags[i]
    end

    if self.demote_excess_real_flags
        and original_race_flag_count > original_real_count then

        local kept_flags = {}

        for _, flag in pairs(ordered_flags) do
            kept_flags[flag] = true
        end

        for _, flag in ipairs(original_flags) do

            if not kept_flags[flag] then

                local original_type = readword(flag + 0x10)
                local original_index =
                    readword(flag + self.checkpoint_index_offset)

                writeword(
                    flag + 0x10,
                    self.demoted_flag_type
                )

                hprintf(string.format(
                    "[DEMOTE] native race flag at 0x%X (was type %d, index %d) demoted to type %d -- map has more real checkpoints than nav_points wants.",
                    flag,
                    original_type,
                    original_index,
                    self.demoted_flag_type
                ))
            end
        end
    end

    hprintf(string.format(
        "Race CPs: runtime=%d, scenario flags=%d (original=%d, promoted=%d), real=%d, testing up to=%d",
        runtime_count,
        #race_flags,
        original_race_flag_count,
        promoted_count,
        real_count,
        total_count
    ))

    for index = 1, total_count do

        local point = self.nav_points[index]
        local runtime =
            self.race_locations + (index - 1) * 0x20

        local is_original_real =
            index <= original_real_count

        local is_promoted =
            index > original_real_count
            and index <= real_count

        local is_real =
            is_original_real or is_promoted

        if is_real then

            local scenario_flag

            if is_original_real then
                scenario_flag = ordered_flags[index]
            else
                scenario_flag =
                    race_flags[
                        original_race_flag_count
                        + (index - original_real_count)
                    ]
            end

            self.checkpoint_index_to_nav_index[
                readword(
                    scenario_flag + self.checkpoint_index_offset
                )
            ] = index

            if not self.original_nav_points[index] then

                self.original_nav_points[index] = {
                    name = point.name,

                    x = readfloat(runtime),
                    y = readfloat(runtime + 0x4),
                    z = readfloat(runtime + 0x8),

                    scenario_x = readfloat(scenario_flag),
                    scenario_y = readfloat(scenario_flag + 0x4),
                    scenario_z = readfloat(scenario_flag + 0x8),
                }
            end

            writefloat(scenario_flag, point.x)
            writefloat(scenario_flag + 0x4, point.y)
            writefloat(scenario_flag + 0x8, point.z)
        end

        -- Write every requested checkpoint to the runtime array.
        -- Experimental checkpoints have no scenario Race flag.

        writefloat(runtime, point.x)
        writefloat(runtime + 0x4, point.y)
        writefloat(runtime + 0x8, point.z)

        local packs = {}

        for pack_number = 1, index do

            local dx, dy =
                grid_offset(
                    pack_number,
                    index,
                    self.health_pack_spacing
                )

            local pack_x = point.x + dx
            local pack_y = point.y + dy

            local health_pack_id =
                self:_spawn_health_pack(
                    pack_x,
                    pack_y,
                    point.z
                )

            if not health_pack_id then

                hprintf(string.format(
                    "Failed to spawn health pack %d/%d for CP %d '%s'.",
                    pack_number,
                    index,
                    index,
                    point.name
                ))

            else

                packs[#packs + 1] = {
                    id = health_pack_id,
                    x = pack_x,
                    y = pack_y,
                    z = point.z
                }
            end
        end

        self.health_pack_objects[index] = packs

        local category =
            is_original_real
                and "REAL"
                or (is_promoted and "PROMOTED" or "EXPERIMENTAL")

        hprintf(string.format(
            "[%s] CP %d '%s' at %.3f, %.3f, %.3f - spawned %d health pack(s)",
            category,
            index,
            point.name,
            point.x,
            point.y,
            point.z,
            #packs
        ))
    end

    return true, string.format(
        "Updated %d real (%d original + %d promoted) + %d experimental race checkpoints.",
        real_count,
        original_real_count,
        promoted_count,
        total_count - real_count
    )
end

-- Recreate health packs that were picked up or otherwise removed.
-- Keep all errors inside pcall so the timer cannot be disabled.

function RaceCheckpoints:_respawn_missing_health_packs()

    local ok, err = pcall(function()

        for index, packs in pairs(self.health_pack_objects) do

            for pack_number, data in pairs(packs) do

                if not getobject(data.id) then

                    local new_id =
                        self:_spawn_health_pack(
                            data.x,
                            data.y,
                            data.z
                        )

                    if not new_id then

                        hprintf(string.format(
                            "Failed to respawn health pack %d for CP %d.",
                            pack_number,
                            index
                        ))

                    else
                        data.id = new_id
                    end
                end
            end
        end
    end)

    if not ok then
        hprintf(
            "[race-checkpoints] _respawn_missing_health_packs error (recovered): "
            .. tostring(err)
        )
    end

    return true
end

-- Wait for the native checkpoint builder, update the track, then reset
-- the map so the engine rebuilds its checkpoint list.

function RaceCheckpoints:_deferred_update_race_checkpoints()

    -- Look up the tag after the map has finished loading. Doing this
    -- during OnNewGame can return a stale tag id during the transition.

    self.health_pack_tag_id =
        gettagid(
            self.health_pack_tag_class,
            self.health_pack_tag_name
        )

    local _, message =
        self:_update_race_checkpoints()

    hprintf("[race-checkpoints] " .. message)

    local now = getticks()

    if not self.last_self_triggered_reset_tick
        or (now - self.last_self_triggered_reset_tick)
            > self.race_reset_cooldown_ms then

        self.last_self_triggered_reset_tick = now

        hprintf(
            "[race-checkpoints] Self-triggering sv_map_reset to apply checkpoint changes this round."
        )

        svcmd("sv_map_reset")
    end

    return false
end

-- Send one page of the configured nav point list to a player.

function RaceCheckpoints:_send_navs_list(player, page)

    local total_pages =
        math.max(
            1,
            math.ceil(#self.nav_points / self.navs_page_size)
        )

    page =
        math.min(
            math.max(page or 1, 1),
            total_pages
        )

    local first_index =
        (page - 1) * self.navs_page_size + 1

    local last_index =
        math.min(
            first_index + self.navs_page_size - 1,
            #self.nav_points
        )

    local lines = {
        string.format(
            "Nav points (page %d/%d):",
            page,
            total_pages
        )
    }

    for index = first_index, last_index do

        lines[#lines + 1] =
            string.format(
                "%d - %s",
                index,
                self.nav_points[index].name
            )
    end

    if page < total_pages then

        lines[#lines + 1] =
            string.format(
                "Type '%s %d' for more.",
                self.navs_chat_command,
                page + 1
            )
    end

    pcall(
        privatesay,
        player,
        table.concat(lines, "\n")
    )
end

-- Start the health-pack respawn timer.

function RaceCheckpoints:on_script_load()

    self.health_pack_timer_id =
        registertimer(
            self.health_pack_poll_interval_ms,
            self._health_pack_timer_fn
        )
end

-- Stop the health-pack respawn timer.

function RaceCheckpoints:on_script_unload()

    if self.health_pack_timer_id then

        removetimer(self.health_pack_timer_id)

        self.health_pack_timer_id = nil
    end
end

-- Handle the optional nav list chat command.
-- Everything else passes through unchanged.

function RaceCheckpoints:on_server_chat(
    player,
    chat_type,
    message
)

    if not player or not self.navs_chat_command then
        return
    end

    local text = trim(message):lower()

    local page =
        text:match(
            "^" .. self.navs_chat_command .. "%s*(%d*)$"
        )

    if page then

        self:_send_navs_list(
            player,
            tonumber(page)
        )

        return false
    end
end

-- Reset per-round state and defer the checkpoint update until the
-- native Race checkpoint builder has populated race_globals.

function RaceCheckpoints:on_new_game(map)

    self.health_pack_objects = {}

    registertimer(
        self.race_checkpoint_update_delay_ms,
        self._deferred_update_fn
    )
end

return RaceCheckpoints