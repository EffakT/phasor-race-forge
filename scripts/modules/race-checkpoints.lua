--[[
    race-checkpoints.lua - reusable Phasor Race checkpoint module

    Relocates, adds, and removes Race gametype checkpoints on a
    scenario, and spawns the visual markers used to show them.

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
                {name = "First checkpoint",  x = 0,  y = 0,  z = 0},
                {name = "Second checkpoint", x = 10, y = 0,  z = 0},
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
        function OnObjectInteraction(player, objid, mapid)
            return track:on_object_interaction(player, objid, mapid)
        end
        function OnServerChat(player, chat_type, message)
            return track:on_server_chat(player, chat_type, message)
        end

    OnGameEnd, OnPlayerJoin, and OnPlayerLeave are not needed. This
    module has no round-scoped player state, and the health-pack timer
    runs for the lifetime of the script.

    OnObjectInteraction should be wired. Without it, the module's own
    markers are pickupable like ordinary equipment or flags, and they
    vanish until the next respawn poll instead of staying put as
    visual markers.

    OnServerChat is only needed when navs_chat_command is configured.

    See ba-track-1.lua for the complete BoardingAction example. See
    bg-track-1.lua for a thinner Blood Gulch example that uses the same
    checkpoint module without custom vehicles, portals, or flingers.

    Each Phasor script has its own Lua state, so separate map scripts
    cannot interfere with this module's globals. Multiple
    RaceCheckpoints instances can also be created within one script.
    Timer callbacks use unique global function names so each instance
    has its own timer trampoline.


    CONFIGURATION
    =============

    Required:

      nav_points
        Ordered list of {name, x, y, z, facing, bearing} checkpoints.
        facing and bearing are optional radians. See NAV POINT MARKERS.
        The length of this list is how many checkpoints the track
        requests.

    Optional:

      promote_spare_flags
        Defaults to true.

        Add checkpoints beyond the map's native Race-flag count by
        repurposing safe spare netgame flags.

      demote_excess_real_flags
        Defaults to true.

        If the map has more native Race flags than the track needs, the
        unused ones are changed to a non-Race type.

      safe_spare_flag_types
        Defaults to {[0]=true, [1]=true, [2]=true, [8]=true}.

        Netgame flag types considered safe to repurpose. Do not expand
        this list without checking what the flag type does on the map.
        See SAFE SPARE FLAG TYPES.

      max_total_checkpoints
        Defaults to 32.

        Maximum number of configured nav_points processed by this
        module. This is a track setting.

      max_checkpoint_index
        Defaults to 32.

        Maximum checkpoint_index supported by the engine. This is
        separate from max_total_checkpoints because it is an engine
        limitation, not a track setting. Only change it after Ghidra
        confirms a different server build.

      flag_spacing
        Defaults to 0.8.

        Distance between the two flags and the line's center, along the
        point's own facing. This is unrelated to the health-pack
        caret's fixed spacing.

      health_pack_poll_interval_ms
        Defaults to 2000.

        How often missing or displaced markers are checked and
        respawned.

      health_pack_max_retry_interval_ms
        Defaults to 60000.

        Cap on the per-marker respawn backoff. A marker that keeps
        failing is still retried, just less often once it has backed
        off.

      health_pack_drift_tolerance
        Defaults to 1.0.

        How far a marker may drift horizontally, in world units, before
        it is treated as displaced.

      race_checkpoint_update_delay_ms
        Defaults to 250.

        Delay before changing the checkpoint data. The native Race
        checkpoint builder has to run first.

      race_reset_cooldown_ms
        Defaults to 5000.

        Minimum time between module-triggered map resets. Compared
        against getticks() after converting milliseconds to game ticks
        at 30 Hz. Explicit nil means the default; 0 is valid and
        disables the cooldown.

      navs_chat_command
        Defaults to nil, which leaves the command off.

        Set this to a string such as "navs" to opt into a chat command
        that lists nav_points by number and name, with pagination.

      navs_page_size
        Defaults to 4.

        Only relevant when navs_chat_command is set. Native Halo chat
        clients only display 6 lines at once, and each page is one
        header, the body lines, and a footer on every page but the
        last. 4 is the most that still fits.

      debug_flagidx
        Defaults to false.

        Enables detailed logging of scenario Race flag indices.

      race_globals_address / race_locations
        Defaults to 0x639FA0 and 0x670F40 on the retail PC dedicated
        server (haloded.exe). Only override these for a different
        server build after confirming the layout.


    NAV POINT MARKERS
    =================

    Every checkpoint uses the same fixed 7-marker layout. This is not
    configurable from the consuming track script.

    Two flags sit on a straight line through the checkpoint, spaced
    flag_spacing apart, along the point's own facing (default 0). The
    first of those positions is the checkpoint's exact point.

    Centered on that line's middle is a five-point directional caret of
    health packs. The caret points along bearing when the nav point
    sets it, otherwise toward the next checkpoint in sequence, wrapping
    to the first after the last.

    facing and bearing are independent. The flags use facing. The caret
    uses bearing, or the automatic next-checkpoint direction when
    bearing is omitted. Checkpoint-progress powerup drops sit on this
    same center, not along the caret arms, so bearing rotates the
    visual arrow only.

    The layout is decided here rather than left for each track script
    to redecide.


    PUBLIC ACCESSORS
    ================

      track:checkpoint_name(checkpoint_index)

        Returns the configured nav-point name for an engine
        checkpoint_index, or nil if that index is not currently mapped.

      track:first_checkpoint_name()

        Returns the name of nav_points[1]. Used by the
        checkpoint-progress module when it needs to describe the next
        checkpoint after a lap.

      track:checkpoint_position(checkpoint_index)

        Same mapping as checkpoint_name, but returns the nav point's
        x, y, z coordinates. Used for checkpoint-progress.lua's
        optional powerup drop.

      track:first_checkpoint_position()

        Coordinates of nav_points[1]. The lap-complete wraparound twin
        of first_checkpoint_name.


    HOW RACE CHECKPOINTS WORK
    =========================

    The important part of this module comes from the native checkpoint
    builder found in Ghidra (ProcessRaceTrackFlagIndices /
    InitializeRaceEngine) on the retail PC dedicated server
    (haloded.exe). See docs/MAX-RACE-CHECKPOINTS.md.

    Each scenario netgame flag contains:

      +0x10  flag type
      +0x12  checkpoint_index

    For Race flags, the engine uses checkpoint_index as the bit
    position in race_globals (0x639FA0) and as the index into
    race_locations (0x670F40).

    checkpoint_index is therefore the actual link between the scenario
    flag and the runtime checkpoint slot.

    The engine does not assign checkpoints from tag iteration order,
    and there is no need to match them by position.

    max_checkpoint_index is 32. That is the engine's checkpoint
    bitmask limit.


    UPDATE PROCESS
    ==============

    OnNewGame:

      1. Find the scenario tag and its netgame flags.

      2. Find the existing Race flags and record their
         checkpoint_index values.

      3. Find spare flags whose types are explicitly considered safe.

      4. Promote spare flags when more checkpoints are requested than
         the map originally contains. Promotion stays inside the
         existing flags array. It does not grow the array.

      5. Sort the original Race flags by checkpoint_index so they are
         assigned to nav_points in the same order the engine uses.

      6. Demote unused native Race flags when the track requests fewer
         checkpoints than the map contains.

      7. Write each checkpoint position into both the scenario flag
         and race_locations.

      8. Spawn the seven visual markers.

    If there are not enough safe spare flags to represent every
    requested checkpoint, the remaining checkpoints are written to
    race_locations only. These are useful for testing and
    visualization, but they do not have a corresponding scenario Race
    flag and cannot be made into normal engine checkpoints by this
    module.


    WHY THE MAP IS RESET
    ====================

    The native Race checkpoint list is built before OnNewGame runs.

    Phasor therefore cannot simply change the scenario flags and expect
    the engine to immediately rebuild its runtime checkpoint list.

    The module waits 250ms, changes the checkpoint data, then runs:

        sv_map_reset

    sv_map_reset is a native dedicated-server command. Live testing
    shows the reset re-fires Phasor's OnNewGame, so the deferred update
    runs again against the already-patched tag. That second pass is
    idempotent. A cooldown prevents the module from repeatedly
    resetting the map.

    The reset makes newly promoted checkpoints usable in the same
    round.


    SAFE SPARE FLAG TYPES
    =====================

    The type numbers come from Invader's published HEK scenario
    definitions. The default allowlist is:

      0 = CTF flag
      1 = CTF vehicle
      2 = Oddball spawn
      8 = KOTH hill

    These belong to other gametypes, or are unused, and stay dormant
    while the server is running Race. Type 0 has also been live-tested.

    Type 3 is the Race flag itself and never reaches the spare-flag
    path.

    Type 4 (Race vehicle) is excluded because Race still reads it for
    vehicle spawns.

    Types 6 and 7 (teleport from/to) are excluded because they are not
    limited to another gametype. Teleporters stay active during Race,
    so repurposing one can break map traversal.

    This allowlist is intentionally conservative. A flag type should
    only be added after its runtime use has been verified.


    MARKERS
    =======

    Markers are created with createobject. The call is always
    pcall-guarded because a tag id can go stale during a map
    transition. A failed initial spawn is still tracked with id = nil
    so the poller can retry it.

    Packs are ground-clamped with a short vertical probe before
    spawning. The probe is deliberately small so roof geometry does
    not get selected when a checkpoint is placed near a covered
    entrance.

    Markers are destroyed when picked up or knocked far enough from
    their placed position, so a timer checks for missing or drifted
    objects and recreates them.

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

-- Retail PC dedicated-server binary constants (haloded.exe).
-- These come from Ghidra (ProcessRaceTrackFlagIndices / InitializeRaceEngine)
-- and describe the compiled engine layout, not a particular map. Only
-- override them after confirming a different server build.
local DEFAULT_RACE_GLOBALS_ADDRESS = 0x639FA0
local DEFAULT_RACE_LOCATIONS = 0x670F40
local DEFAULT_NETGAME_FLAGS_OFFSET = 0x378
local DEFAULT_NETGAME_FLAG_SIZE = 0x94
local DEFAULT_RACE_FLAG_TYPE = 3
local DEFAULT_CHECKPOINT_INDEX_OFFSET = 0x12
local DEFAULT_MAX_CHECKPOINT_INDEX = 0x20
local DEFAULT_DEMOTED_FLAG_TYPE = 0

-- Maximum number of nav_points this module will process.
-- This is a track setting, separate from the engine's checkpoint_index
-- limit above.
local DEFAULT_MAX_TOTAL_CHECKPOINTS = 32

-- Scenario netgame flag types that can safely be used as spare flags.
-- The type numbers come from Invader's published HEK scenario
-- definitions. Types 0, 1, 2, and 8 belong to other gametypes (or are
-- unused) and stay dormant during Race. Type 0 has also been live-tested.
-- Type 4 is excluded because Race still reads it for vehicle spawns.
-- Types 6 and 7 are excluded because teleporters stay active in Race.
local DEFAULT_SAFE_SPARE_FLAG_TYPES = {[0] = true, [1] = true, [2] = true, [8] = true}

-- Marker tags for the fixed 7-object nav layout. These are not
-- configurable from the consuming track script.
local FLAG_TAG_CLASS = "weap"
local FLAG_TAG_NAME = "weapons\\flag\\flag"
local HEALTH_PACK_TAG_CLASS = "eqip"
local HEALTH_PACK_TAG_NAME = "powerups\\health pack"

-- Distance between the two flags and the line's center, along facing.
-- This is unrelated to ARROW_SPACING below.
local DEFAULT_FLAG_SPACING = 0.8
-- Distance between the caret tip and its wings. Fixed, unlike flag_spacing.
local ARROW_SPACING = 0.25
local DEFAULT_HEALTH_PACK_POLL_INTERVAL_MS = 2000
-- Cap on the per-marker respawn backoff. A marker that keeps failing
-- is still retried, just less often once it has backed off.
local DEFAULT_HEALTH_PACK_MAX_RETRY_INTERVAL_MS = 60000
-- How far a marker may drift horizontally before it is treated as
-- displaced. getobject() cannot see this: a knocked marker is still a
-- valid object, just in the wrong place.
local DEFAULT_HEALTH_PACK_DRIFT_TOLERANCE = 1.0
local DEFAULT_RACE_CHECKPOINT_UPDATE_DELAY_MS = 250
local DEFAULT_RACE_RESET_COOLDOWN_MS = 5000
-- Native Halo chat clients only show 6 lines at once. Each nav list
-- page is one header, the body lines, and a footer on every page but
-- the last, so 4 body lines is the most that still fits.
local NAVS_CHAT_DISPLAY_LIMIT = 6
local DEFAULT_NAVS_PAGE_SIZE = NAVS_CHAT_DISPLAY_LIMIT - 2

-- Halo simulation rate used when converting *_ms values that are
-- compared against getticks(). One second is 30 game ticks.
local GAME_TICKS_PER_SECOND = 30

-- Convert milliseconds to game ticks.
local function ms_to_game_ticks(ms)
    return math.max(0, math.ceil((ms or 0) * GAME_TICKS_PER_SECOND / 1000))
end

-- Return the configured value, or the default when the key is omitted.
local function config_or_default(config, key, default)
    if config[key] ~= nil then
        return config[key]
    end
    return default
end

-- How far above and below a requested z to search for the ground.
-- The probe is deliberately short so roof geometry is not selected
-- when a marker sits near a covered entrance.
local GROUND_PROBE_ABOVE = 1.0
local GROUND_PROBE_BELOW = 1.0
-- Extra height above the found surface so a marker is not clipped into
-- a sloped or uneven floor.
local GROUND_CLEARANCE = 0.15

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

-- Count the checkpoints represented by a race_globals mask.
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

-- math.atan2 is not guaranteed to exist. Fall back to two-argument
-- math.atan when it is missing.
local atan2 = math.atan2 or function(y, x) return math.atan(y, x) end

-- Return the direction from this checkpoint toward the next one.
-- After the last checkpoint, wrap to the first so the track loops.
local function facing_to_next_point(nav_points, index, count)
    local next_index = (index < count) and (index + 1) or 1
    local current, next_point = nav_points[index], nav_points[next_index]
    return atan2(next_point.y - current.y, next_point.x - current.x)
end

-- Offset of a point along a straight line through the origin.
-- The first point is always (0, 0). Used for the two flags.
local function line_offset(pack_number, spacing, facing)
    local step = (pack_number - 1) * spacing
    return math.cos(facing) * step, math.sin(facing) * step
end

-- Offset of one point on the five-marker directional caret.
-- Pack 1 is the tip at (0, 0). Packs 2 and 3 form the right arm,
-- packs 4 and 5 the left. The shape is horizontal only; direction
-- comes from the caret itself, not from rotating any object.
local function arrow_offset(pack_number, spacing, facing)
    if pack_number == 1 then
        return 0, 0
    end
    local forward_x, forward_y = math.cos(facing), math.sin(facing)
    local right_x, right_y = -forward_y, forward_x
    local side = (pack_number == 2 or pack_number == 3) and 1 or -1
    local step = (pack_number == 2 or pack_number == 4) and 1 or 2
    return -forward_x * spacing * step + right_x * spacing * step * side,
           -forward_y * spacing * step + right_y * spacing * step * side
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
    self.max_total_checkpoints = config_or_default(config, "max_total_checkpoints", DEFAULT_MAX_TOTAL_CHECKPOINTS)
    self.max_checkpoint_index = config_or_default(config, "max_checkpoint_index", DEFAULT_MAX_CHECKPOINT_INDEX)

    self.flag_spacing = config_or_default(config, "flag_spacing", DEFAULT_FLAG_SPACING)
    self.health_pack_poll_interval_ms =
        config_or_default(config, "health_pack_poll_interval_ms", DEFAULT_HEALTH_PACK_POLL_INTERVAL_MS)
    self.health_pack_max_retry_interval_ms =
        config_or_default(config, "health_pack_max_retry_interval_ms", DEFAULT_HEALTH_PACK_MAX_RETRY_INTERVAL_MS)
    self.health_pack_drift_tolerance =
        config_or_default(config, "health_pack_drift_tolerance", DEFAULT_HEALTH_PACK_DRIFT_TOLERANCE)
    self.race_checkpoint_update_delay_ms =
        config_or_default(config, "race_checkpoint_update_delay_ms", DEFAULT_RACE_CHECKPOINT_UPDATE_DELAY_MS)
    self.race_reset_cooldown_ms =
        config_or_default(config, "race_reset_cooldown_ms", DEFAULT_RACE_RESET_COOLDOWN_MS)

    -- Opt-in. Left nil unless the consuming script sets a command name.
    self.navs_chat_command = config.navs_chat_command
    self.navs_page_size = config_or_default(config, "navs_page_size", DEFAULT_NAVS_PAGE_SIZE)

    self.debug_flagidx = config.debug_flagidx or false

    self.race_globals_address = config_or_default(config, "race_globals_address", DEFAULT_RACE_GLOBALS_ADDRESS)
    self.race_locations = config_or_default(config, "race_locations", DEFAULT_RACE_LOCATIONS)
    self.netgame_flags_offset = config_or_default(config, "netgame_flags_offset", DEFAULT_NETGAME_FLAGS_OFFSET)
    self.netgame_flag_size = config_or_default(config, "netgame_flag_size", DEFAULT_NETGAME_FLAG_SIZE)
    self.race_flag_type = config_or_default(config, "race_flag_type", DEFAULT_RACE_FLAG_TYPE)
    self.checkpoint_index_offset = config_or_default(config, "checkpoint_index_offset", DEFAULT_CHECKPOINT_INDEX_OFFSET)
    self.demoted_flag_type = config_or_default(config, "demoted_flag_type", DEFAULT_DEMOTED_FLAG_TYPE)

    self.original_nav_points = {}
    self.health_pack_objects = {}
    -- Object id -> true for every live marker. Kept as a flat set so
    -- on_object_interaction can check it quickly.
    self.health_pack_ids = {}
    self.health_pack_timer_id = nil
    self._deferred_timer_id = nil
    -- Resolved each round in _deferred_update_race_checkpoints.
    self.flag_tag_id = nil
    self.health_pack_tag_id = nil
    self._health_pack_poll_tick = 0
    self.checkpoint_index_to_nav_index = {}
    self.last_self_triggered_reset_tick = nil

    -- registertimer/removetimer identify callbacks by global function name,
    -- so each instance gets its own trampoline.
    local id = next_instance_id
    self._health_pack_timer_fn = string.format("__RaceCheckpoints_%d_HealthPackTimer", id)
    self._deferred_update_fn = string.format("__RaceCheckpoints_%d_DeferredUpdate", id)

    _G[self._health_pack_timer_fn] = function() return self:_respawn_missing_health_packs() end
    _G[self._deferred_update_fn] = function() return self:_deferred_update_race_checkpoints() end

    return self
end

-- Translate an engine checkpoint_index to the configured nav-point name.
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

-- Translate an engine checkpoint_index to the configured nav-point
-- coordinates.
function RaceCheckpoints:checkpoint_position(checkpoint_index)
    local nav_index = self.checkpoint_index_to_nav_index[checkpoint_index]
    local point = nav_index and self.nav_points[nav_index]
    if not point then
        return nil
    end
    return point.x, point.y, point.z
end

-- Return the first configured checkpoint coordinates.
function RaceCheckpoints:first_checkpoint_position()
    local point = self.nav_points[1]
    if not point then
        return nil
    end
    return point.x, point.y, point.z
end

-- createobject respawn parameters for markers.
--
-- do_respawn is only used for vehicles, so it stays false here.
-- Passing nil for respawn_time leaves the marker's idle-decay unset,
-- so the object does not expire just from sitting untouched. It only
-- disappears if it is actually destroyed, which the poll loop then
-- sees through getobject().
local HEALTH_PACK_RESPAWN_TIME = nil
local HEALTH_PACK_DO_RESPAWN = false

-- Spawn one marker at the requested position, ground-clamped first.
function RaceCheckpoints:_spawn_health_pack(tag_id, x, y, z)
    if not tag_id then
        return nil, "tag_id is not set yet"
    end
    z = clamp_above_ground(x, y, z)
    -- createobject takes a tag id. It can raise an error if the tag id
    -- becomes stale during a map transition, so guard the call.
    local ok, id = pcall(
        createobject, tag_id, 0,
        HEALTH_PACK_RESPAWN_TIME, HEALTH_PACK_DO_RESPAWN, x, y, z
    )
    if not ok then
        return nil, id -- id holds the pcall error message here
    end
    if not id then
        return nil, "createobject returned nil"
    end
    return id, nil, z
end

-- Build this checkpoint's seven marker points.
-- Two flags sit on a line through the point, along facing. A five-point
-- health-pack caret sits on the line's center and aims along bearing,
-- or toward the next checkpoint when bearing is omitted.
function RaceCheckpoints:_build_nav_marker_points(point, index, total_count)
    local flag_facing = point.facing or 0

    local points = {}

    local dx1, dy1 = line_offset(1, self.flag_spacing, flag_facing)
    points[#points + 1] = {x = point.x + dx1, y = point.y + dy1, z = point.z, tag_id = self.flag_tag_id}

    local cdx, cdy = line_offset(2, self.flag_spacing, flag_facing)
    local center_x, center_y = point.x + cdx, point.y + cdy

    -- Optional bearing aims the caret; otherwise auto toward next CP.
    local arrow_facing = point.bearing or facing_to_next_point(self.nav_points, index, total_count)

    for pack_number = 1, 5 do
        local adx, ady = arrow_offset(pack_number, ARROW_SPACING, arrow_facing)
        points[#points + 1] = {x = center_x + adx, y = center_y + ady, z = point.z, tag_id = self.health_pack_tag_id}
    end

    local dx3, dy3 = line_offset(3, self.flag_spacing, flag_facing)
    points[#points + 1] = {x = point.x + dx3, y = point.y + dy3, z = point.z, tag_id = self.flag_tag_id}

    return points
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
    -- Count every non-Race flag type so the log shows which types exist
    -- on the map and which ones are eligible for promotion.
    local other_type_counts = {}

    for index = 0, flags_count - 1 do
        local flag = flags + index * self.netgame_flag_size
        local flag_type = readword(flag + 0x10)
        if flag_type == self.race_flag_type then
            race_flags[#race_flags + 1] = flag
            -- +0x12 is the actual link between this scenario flag and
            -- its runtime checkpoint slot.
            local checkpoint_index = readword(flag + self.checkpoint_index_offset)
            used_checkpoint_indices[checkpoint_index] = true
            if self.debug_flagidx then
                log_msg(4, string.format(
                    "[FLAGIDX] race flag #%d = tag index %d, addr=0x%X, checkpoint_index=%d",
                    #race_flags, index, flag, checkpoint_index
                ))
                hprintf(string.format(
                    "[FLAGIDX] race flag #%d = tag index %d, addr=0x%X, checkpoint_index=%d",
                    #race_flags, index, flag, checkpoint_index
                ))
            end
        else
            other_type_counts[flag_type] = (other_type_counts[flag_type] or 0) + 1
            if self.safe_spare_flag_types[flag_type] then
                spare_flags[#spare_flags + 1] = flag
            end
        end
    end

    for flag_type, count in pairs(other_type_counts) do
        log_msg(4, string.format(
            "[FLAGTYPES] %d non-race netgame flag(s) of type %d (%s).",
            count, flag_type, self.safe_spare_flag_types[flag_type] and "safe, spare-eligible" or "excluded, not spare-eligible"
        ))
        hprintf(string.format(
            "[FLAGTYPES] %d non-race netgame flag(s) of type %d (%s).",
            count, flag_type, self.safe_spare_flag_types[flag_type] and "safe, spare-eligible" or "excluded, not spare-eligible"
        ))
    end

    return race_flags, spare_flags, used_checkpoint_indices
end

-- Update the scenario flags and runtime Race checkpoint locations.
function RaceCheckpoints:_update_race_checkpoints()
    local original_mask = readdword(self.race_globals_address)
    log_msg(4, string.format(
        "[DEBUG] race_globals @ 0x%X = mask 0x%X",
        self.race_globals_address, original_mask
    ))
    hprintf(string.format(
        "[DEBUG] race_globals @ 0x%X = mask 0x%X",
        self.race_globals_address, original_mask
    ))
    
    local runtime_count = checkpoint_count(original_mask)
    local race_flags, spare_flags, used_checkpoint_indices = self:_get_race_flag_addresses()

    if not race_flags then
        return false, spare_flags
    end

    -- Cleared in place so other modules holding a reference to this
    -- table continue to see updates.
    for checkpoint_index in pairs(self.checkpoint_index_to_nav_index) do
        self.checkpoint_index_to_nav_index[checkpoint_index] = nil
    end

    -- Existing Race flags are used first. Safe spare flags are promoted
    -- only when more checkpoints are requested than the map already has.
    -- Any remaining shortfall is written to the runtime array only.
    local total_count = math.min(#self.nav_points, self.max_total_checkpoints)
    local original_race_flag_count = #race_flags
    local original_flags = {}

    for i = 1, original_race_flag_count do
        original_flags[i] = race_flags[i]
    end

    if self.promote_spare_flags then
        local needed = math.max(0, total_count - original_race_flag_count)
        local promote_count = math.min(needed, #spare_flags)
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
                log_msg(4, string.format(
                    "[PROMOTE] spare flag %d: no free checkpoint index left (max %d).",
                    i, self.max_checkpoint_index
                ))
                hprintf(string.format(
                    "[PROMOTE] spare flag %d: no free checkpoint index left (max %d).",
                    i, self.max_checkpoint_index
                ))
                break
            end

            local original_type = readword(flag + 0x10)
            local original_index = readword(flag + self.checkpoint_index_offset)
            writeword(flag + 0x10, self.race_flag_type)
            writeword(flag + self.checkpoint_index_offset, checkpoint_index)
            race_flags[#race_flags + 1] = flag
            log_msg(4, string.format(
                "[PROMOTE] spare flag %d (was type %d, index %d) promoted to race flag %d with checkpoint_index=%d.",
                i, original_type, original_index, #race_flags, checkpoint_index
            ))
            hprintf(string.format(
                "[PROMOTE] spare flag %d (was type %d, index %d) promoted to race flag %d with checkpoint_index=%d.",
                i, original_type, original_index, #race_flags, checkpoint_index
            ))
        end
    end

    local original_real_count = math.min(#self.nav_points, original_race_flag_count, runtime_count)
    local promoted_count = #race_flags - original_race_flag_count
    local real_count = original_real_count + promoted_count

    -- The engine uses checkpoint_index to associate a flag with its
    -- runtime slot, so order the original flags by that field.
    table.sort(original_flags, function(a, b)
        local ia = readword(a + self.checkpoint_index_offset)
        local ib = readword(b + self.checkpoint_index_offset)
        if ia == ib then
            return a < b -- deterministic tie-break by address
        end
        return ia < ib
    end)

    -- ordered_flags[i] is the original flag serving nav_points[i],
    -- lowest checkpoint_index first.
    local ordered_flags = {}
    for i = 1, original_real_count do
        ordered_flags[i] = original_flags[i]
    end

    if self.demote_excess_real_flags and original_race_flag_count > original_real_count then
        local kept_flags = {}
        for _, flag in pairs(ordered_flags) do
            kept_flags[flag] = true
        end

        for _, flag in ipairs(original_flags) do
            if not kept_flags[flag] then
                local original_type = readword(flag + 0x10)
                local original_index = readword(flag + self.checkpoint_index_offset)
                writeword(flag + 0x10, self.demoted_flag_type)
                log_msg(4, string.format(
                    "[DEMOTE] native race flag at 0x%X (was type %d, index %d) demoted to type %d -- map has more real checkpoints than nav_points wants.",
                    flag, original_type, original_index, self.demoted_flag_type
                ))
                hprintf(string.format(
                    "[DEMOTE] native race flag at 0x%X (was type %d, index %d) demoted to type %d -- map has more real checkpoints than nav_points wants.",
                    flag, original_type, original_index, self.demoted_flag_type
                ))
            end
        end
    end

    log_msg(4, string.format(
        "Race CPs: runtime=%d, scenario flags=%d (original=%d, promoted=%d), real=%d, testing up to=%d",
        runtime_count,
        #race_flags,
        original_race_flag_count,
        promoted_count,
        real_count,
        total_count
    ))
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
        local runtime = self.race_locations + (index - 1) * 0x20
        local is_original_real = index <= original_real_count
        local is_promoted = index > original_real_count and index <= real_count
        local is_real = is_original_real or is_promoted

        if is_real then
            local scenario_flag
            if is_original_real then
                scenario_flag = ordered_flags[index]
            else
                scenario_flag = race_flags[original_race_flag_count + (index - original_real_count)]
            end

            self.checkpoint_index_to_nav_index[readword(scenario_flag + self.checkpoint_index_offset)] = index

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

        writefloat(runtime, point.x)
        writefloat(runtime + 0x4, point.y)
        writefloat(runtime + 0x8, point.z)

        local marker_points = self:_build_nav_marker_points(point, index, total_count)

        local packs = {}
        for pack_number, marker_point in ipairs(marker_points) do
            log_msg(4, string.format(
                "[race-checkpoints] Spawning marker: CP %d '%s' pack %d/%d at %.3f, %.3f, %.3f.",
                index, point.name, pack_number, #marker_points, marker_point.x, marker_point.y, point.z
            ))

            local marker_id, spawn_err, placed_z = self:_spawn_health_pack(
                marker_point.tag_id, marker_point.x, marker_point.y, point.z
            )

            if not marker_id then
                log_msg(4, string.format(
                    "[race-checkpoints] Failed to spawn marker: CP %d '%s' pack %d/%d at %.3f, %.3f, %.3f - error: %s",
                    index, point.name, pack_number, #marker_points, marker_point.x, marker_point.y, point.z, tostring(spawn_err)
                ))
                hprintf(string.format(
                    "Failed to spawn marker %d/%d for CP %d '%s'.",
                    pack_number, #marker_points, index, point.name
                ))
                -- Still track the slot (id = nil) so the poller can retry.
                packs[#packs + 1] = {
                    id = nil,
                    tag_id = marker_point.tag_id,
                    x = marker_point.x,
                    y = marker_point.y,
                    z = point.z,
                    fail_count = 1,
                    attempt_count = 0,
                    next_retry_tick = 0,
                }
            else
                log_msg(4, string.format(
                    "[race-checkpoints] Spawned marker: CP %d '%s' pack %d/%d (id 0x%X) at %.3f, %.3f, %.3f.",
                    index, point.name, pack_number, #marker_points, marker_id, marker_point.x, marker_point.y, placed_z
                ))
                -- Track the ground-clamped z, not the requested point.z.
                -- Track tag_id as well so a later respawn recreates the
                -- same marker type at this position.
                packs[#packs + 1] = {
                    id = marker_id,
                    tag_id = marker_point.tag_id,
                    x = marker_point.x,
                    y = marker_point.y,
                    z = placed_z,
                    fail_count = 0,
                    attempt_count = 0,
                    next_retry_tick = 0,
                }
                self.health_pack_ids[marker_id] = true
            end
        end

        self.health_pack_objects[index] = packs
        local category = is_original_real and "REAL" or (is_promoted and "PROMOTED" or "EXPERIMENTAL")
        log_msg(4, string.format(
            "[%s] CP %d '%s' at %.3f, %.3f, %.3f - spawned %d health pack(s)",
            category,
            index,
            point.name,
            point.x,
            point.y,
            point.z,
            #packs
        ))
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

-- Return the backoff delay, in poll ticks, after consecutive failures.
function RaceCheckpoints:_health_pack_retry_delay_ticks(fail_count)
    local max_ticks = math.max(1, math.ceil(self.health_pack_max_retry_interval_ms / self.health_pack_poll_interval_ms))
    -- The exponent is capped well below what would overflow a double.
    local ticks = math.floor(2 ^ math.min(fail_count, 16))
    return math.min(max_ticks, ticks)
end

-- Return whether a tracked marker needs to be recreated.
--
-- A marker is missing when its object id no longer resolves. It has
-- drifted when it is still alive but has moved too far horizontally
-- from where it was placed. Only x/y count; z is ignored because
-- ground clamping and ordinary settle change height without the
-- marker having been knocked aside.
function RaceCheckpoints:_health_pack_needs_respawn(data)
    -- Failed initial spawn leaves id = nil; treat as missing so the
    -- poller can create it.
    if not data.id or not getobject(data.id) then
        return true, "missing", false
    end

    -- getobjectcoords raises an error on an invalid id, so pcall it
    -- rather than trusting the earlier getobject check.
    local ok, cur_x, cur_y = pcall(getobjectcoords, data.id)
    if not ok or not cur_x then
        return false -- couldn't read coords; don't churn on a transient failure
    end

    local dx, dy = cur_x - data.x, cur_y - data.y
    local drift = math.sqrt(dx * dx + dy * dy)
    if drift > self.health_pack_drift_tolerance then
        return true, string.format("drifted %.3f units", drift), true
    end

    return false
end

-- Recreate markers that were picked up, destroyed, or knocked aside.
-- Keep all errors inside pcall so the timer cannot be disabled.
function RaceCheckpoints:_respawn_missing_health_packs()
    local ok, err = pcall(function()
        self._health_pack_poll_tick = self._health_pack_poll_tick + 1
        local tick = self._health_pack_poll_tick

        for index, packs in pairs(self.health_pack_objects) do
            for pack_number, data in pairs(packs) do
                local needs_respawn, reason, still_alive = self:_health_pack_needs_respawn(data)

                if needs_respawn then
                    data.fail_count = data.fail_count or 0
                    data.attempt_count = data.attempt_count or 0
                    data.next_retry_tick = data.next_retry_tick or 0

                    if tick >= data.next_retry_tick then
                        local old_id = data.id
                        data.attempt_count = data.attempt_count + 1

                        log_msg(4, string.format(
                            "[race-checkpoints] Attempting respawn (%s): CP %d pack %d (old id 0x%X) at %.3f, %.3f, %.3f - attempt %d, consecutive failures so far %d.",
                            reason, index, pack_number, old_id or 0, data.x, data.y, data.z, data.attempt_count, data.fail_count
                        ))

                        -- A missing marker is already gone. A drifted
                        -- one is still live and must be destroyed first
                        -- so the replacement does not double up.
                        if still_alive then
                            pcall(destroyobject, old_id)
                        end
                        -- Always drop the old id from the deny set, even
                        -- when create fails -- otherwise a recycled object
                        -- id can wrongly block a real pickup.
                        if old_id then
                            self.health_pack_ids[old_id] = nil
                        end
                        data.id = nil

                        local new_id, spawn_err, placed_z = self:_spawn_health_pack(data.tag_id, data.x, data.y, data.z)

                        if new_id then
                            log_msg(4, string.format(
                                "[race-checkpoints] Respawned health pack: CP %d pack %d (old id 0x%X, new id 0x%X) at %.3f, %.3f, %.3f - succeeded on attempt %d after %d consecutive failure(s).",
                                index, pack_number, old_id or 0, new_id, data.x, data.y, placed_z, data.attempt_count, data.fail_count
                            ))
                            self.health_pack_ids[new_id] = true
                            data.id = new_id
                            data.z = placed_z
                            data.fail_count = 0
                            data.attempt_count = 0
                            data.next_retry_tick = 0
                        else
                            data.fail_count = data.fail_count + 1
                            local delay_ticks = self:_health_pack_retry_delay_ticks(data.fail_count)
                            data.next_retry_tick = tick + delay_ticks

                            log_msg(4, string.format(
                                "[race-checkpoints] Failed to respawn health pack: CP %d pack %d (old id 0x%X) at %.3f, %.3f, %.3f - attempt %d, consecutive failures %d, error: %s. Next retry in ~%d ms.",
                                index, pack_number, old_id or 0, data.x, data.y, data.z,
                                data.attempt_count, data.fail_count, tostring(spawn_err),
                                delay_ticks * self.health_pack_poll_interval_ms
                            ))
                            hprintf(string.format(
                                "Failed to respawn health pack %d for CP %d (%d consecutive failures).",
                                pack_number, index, data.fail_count
                            ))
                        end
                    end
                end
            end
        end
    end)

    if not ok then
        log_msg(4, "[race-checkpoints] _respawn_missing_health_packs error (recovered): " .. tostring(err))
        hprintf("[race-checkpoints] _respawn_missing_health_packs error (recovered): " .. tostring(err))
    end

    return true -- always renew, even after a recovered error
end

-- Wait for the native checkpoint builder, update the track, then reset
-- the map so the engine rebuilds its checkpoint list.
function RaceCheckpoints:_deferred_update_race_checkpoints()
    -- Look up the tags after the map has finished loading. Doing this
    -- during OnNewGame can return a stale tag id during the transition.
    self.flag_tag_id = gettagid(FLAG_TAG_CLASS, FLAG_TAG_NAME)
    self.health_pack_tag_id = gettagid(HEALTH_PACK_TAG_CLASS, HEALTH_PACK_TAG_NAME)

    local _, message = self:_update_race_checkpoints()
    log_msg(4, "[race-checkpoints] " .. message)
    hprintf("[race-checkpoints] " .. message)

    self._deferred_timer_id = nil

    local now = getticks()
    local cooldown_ticks = ms_to_game_ticks(self.race_reset_cooldown_ms)
    if not self.last_self_triggered_reset_tick
        or (now - self.last_self_triggered_reset_tick) > cooldown_ticks then
        self.last_self_triggered_reset_tick = now
        log_msg(4, "[race-checkpoints] Self-triggering sv_map_reset to apply checkpoint changes this round.")
        hprintf("[race-checkpoints] Self-triggering sv_map_reset to apply checkpoint changes this round.")
        svcmd("sv_map_reset")
    end

    return false -- one-shot, don't renew
end

-- Send one page of the configured nav-point list to a player.
function RaceCheckpoints:_send_navs_list(player, page)
    local total_pages = math.max(1, math.ceil(#self.nav_points / self.navs_page_size))
    page = math.min(math.max(page or 1, 1), total_pages)

    local first_index = (page - 1) * self.navs_page_size + 1
    local last_index = math.min(first_index + self.navs_page_size - 1, #self.nav_points)

    local lines = {string.format("Nav points (page %d/%d):", page, total_pages)}
    for index = first_index, last_index do
        lines[#lines + 1] = string.format("%d - %s", index, self.nav_points[index].name)
    end
    if page < total_pages then
        lines[#lines + 1] = string.format("Type '%s %d' for more.", self.navs_chat_command, page + 1)
    end

    pcall(privatesay, player, table.concat(lines, "\n"))
end

-- Destroy every tracked marker and clear the tracking tables.
function RaceCheckpoints:_destroy_all_markers()
    for _, packs in pairs(self.health_pack_objects) do
        for _, data in pairs(packs) do
            if data.id then
                self.health_pack_ids[data.id] = nil
                pcall(destroyobject, data.id)
                data.id = nil
            end
        end
    end
    self.health_pack_objects = {}
    self.health_pack_ids = {}
end

-- Cancel a pending one-shot deferred checkpoint update, if any.
function RaceCheckpoints:_stop_deferred()
    if self._deferred_timer_id then
        removetimer(self._deferred_timer_id)
        self._deferred_timer_id = nil
    end
end

-- Called from the consuming script's OnScriptLoad.
--
-- Start the health-pack respawn timer. It runs continuously rather
-- than being scoped to a single round.
function RaceCheckpoints:on_script_load()
    if self.health_pack_timer_id then
        removetimer(self.health_pack_timer_id)
        self.health_pack_timer_id = nil
    end
    self.health_pack_timer_id = registertimer(self.health_pack_poll_interval_ms, self._health_pack_timer_fn)
end

-- Called from the consuming script's OnScriptUnload.
--
-- Stop timers, destroy tracked markers, and clear the global
-- trampolines.
function RaceCheckpoints:on_script_unload()
    self:_stop_deferred()
    if self.health_pack_timer_id then
        removetimer(self.health_pack_timer_id)
        self.health_pack_timer_id = nil
    end
    self:_destroy_all_markers()
    if self._health_pack_timer_fn then
        _G[self._health_pack_timer_fn] = nil
    end
    if self._deferred_update_fn then
        _G[self._deferred_update_fn] = nil
    end
end

-- Called from the consuming script's OnObjectInteraction.
--
-- Block pickup of this track's own markers. They are visual only.
-- Every other object interaction is left alone.
function RaceCheckpoints:on_object_interaction(player, objid, mapid)
    if self.health_pack_ids[objid] then
        return false
    end
end

-- Called from the consuming script's OnServerChat.
--
-- Handle the optional nav-list chat command. Everything else passes
-- through unchanged.
function RaceCheckpoints:on_server_chat(player, chat_type, message)
    if not player or not self.navs_chat_command then
        return
    end

    local text = trim(message):lower()
    local page = text:match("^" .. self.navs_chat_command .. "%s*(%d*)$")
    if page then
        self:_send_navs_list(player, tonumber(page))
        return false -- it's a command, not a real chat message -- hide it
    end
end

-- Called from the consuming script's OnNewGame.
--
-- Reset per-round marker tracking and defer the checkpoint update
-- until the native Race checkpoint builder has populated race_globals.
function RaceCheckpoints:on_new_game(map)
    self:_stop_deferred()
    self:_destroy_all_markers()

    -- InitializeRaceEngine has to have populated race_globals before
    -- the update reads it. Phasor's OnNewGame appears to fire before
    -- that builder, so the work is deferred rather than run inline.
    self._deferred_timer_id = registertimer(self.race_checkpoint_update_delay_ms, self._deferred_update_fn)
end

return RaceCheckpoints
