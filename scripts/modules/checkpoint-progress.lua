--[[
    checkpoint-progress.lua - reusable Phasor Race checkpoint-progress module

    Polls each connected player's Race checkpoint-hit bitmask. When the
    mask changes -- they touched a new checkpoint, or completed a lap
    and the engine reset the mask -- the module tells them their next
    required checkpoint in chat. A joining player is also greeted with
    their first required checkpoint.

    When nav_points is configured, a driver who hits a checkpoint also
    gets a short-lived powerup above the next one. The drop falls for
    powerup_lifetime_ms and is then destroyed. Pickup is denied through
    OnObjectInteraction; these are visual hints, not gameplay pickups.

    The same drop can fire when the player types next_chat_command
    (for example "nav"). Cooldown is per player and per next-checkpoint
    index, so two quick hits can drop two powerups. Typing the command
    while that same slot is still alive does not spawn a second copy.

    Prefer passing the same nav_points table the RaceCheckpoints
    instance uses, plus race_track for the live index map. Custom
    resolve_checkpoint_name and resolve_checkpoint_position callbacks
    remain available as overrides.

    Optional identifier_x/y/z on a nav point replaces the default
    marker-center drop when that point is next. All three must be
    numbers. Omit all three to use the visual marker center.

    This is a MODULE, not a standalone Phasor script. It does not
    define GetRequiredVersion() or OnScriptLoad(), so Phasor will not
    load it directly.

    HOW TO IMPORT
    =============

    See race-checkpoints.lua for why dofile() and getprofilepath() are
    used to load modules. Pair this module with a race-checkpoints
    track instance:

        local CheckpointProgress = dofile(
            getprofilepath() .. "scripts\\modules\\checkpoint-progress.lua"
        )

        local nav_points = {
            {name = "First checkpoint", x = 0, y = 0, z = 0},
        }

        local track = RaceCheckpoints.new({ nav_points = nav_points })
        local progress = CheckpointProgress.new({
            nav_points = nav_points,
            race_track = track,
            next_chat_command = "nav",
        })

        function GetRequiredVersion() return 200 end
        function OnScriptLoad(processId, game, persistent)
            progress:on_script_load()
        end
        function OnScriptUnload()
            progress:on_script_unload()
        end
        function OnNewGame(map)
            progress:on_new_game(map)
        end
        function OnGameEnd(stage)
            progress:on_game_end(stage)
        end
        function OnPlayerJoin(player)
            progress:on_player_join(player)
        end
        function OnPlayerLeave(player)
            progress:on_player_leave(player)
        end
        function OnServerChat(player, chatType, message)
            return progress:on_server_chat(player, chatType, message)
        end
        function OnObjectInteraction(player, objid, mapid)
            return progress:on_object_interaction(player, objid, mapid)
        end

    OnServerChat is only required when next_chat_command is set.
    OnObjectInteraction is required when powerup drops are enabled.

    See ba-track-1.lua for a complete BoardingAction example.

    Each Phasor script has its own Lua state. Multiple
    CheckpointProgress instances can be created in one script. Each
    instance gets its own uniquely named timer trampoline because
    Phasor identifies timers by a global function name.


    CONFIGURATION
    =============

    Required (one of):

      nav_points
        The same ordered list RaceCheckpoints receives. Enables
        built-in name resolve (wrapping to nav_points[1] on lap
        complete) and built-in position resolve at the visual marker
        center: flag_spacing along point.facing, matching
        race-checkpoints.lua's flag-line center / caret tip.

        Optional nav-point bearing only rotates the caret arms. It
        does not move this powerup center.

        Optional identifier_x, identifier_y, and identifier_z on a
        nav point override that center when that point is next. Use
        this to drop at a teleporter entrance rather than at the
        flag past the exit. All three must be numbers.

      resolve_checkpoint_name
        Legacy or custom name callback if nav_points is not passed.
        function(checkpoint_index) -> string|nil. checkpoint_index
        is nil when the player has hit every required checkpoint.

    Optional:

      race_track = nil
        The RaceCheckpoints instance sharing these nav_points. When
        set, uses its live checkpoint_index_to_nav_index map and
        flag_spacing. If an index is not yet mapped (for example
        before the track's deferred rebuild), falls back to
        sequential assignment: engine index N -> nav_points[N+1].

      flag_spacing = 1
        Marker-center offset along point.facing. Used when
        race_track is nil, or when the track has no flag_spacing of
        its own. Otherwise track.flag_spacing wins.

      powerup_drops = true when nav_points is set, else false
        Set false to keep built-in name resolve without powerup
        drops.

      resolve_checkpoint_name / resolve_checkpoint_position
        Optional overrides for the built-in resolvers.

      poll_interval_ms = 500
        How often player masks are checked.

      next_chat_command = nil
        Opt-in chat command (for example "nav") that repeats the
        next-checkpoint message and, if the player is driving, drops
        the same next-checkpoint powerup as a real hit. When left
        unset, on_server_chat is a no-op.

      powerup_tag_class = "eqip"
        Shared equipment class for both teams.

      powerup_tag_name_red = "powerups\\over shield"
        Red-team drop, and the drop used for everyone in FFA.

      powerup_tag_name_blue = "powerups\\active camouflage"
        Blue-team drop when team play is on. Team comes from
        getteam (0 = red, 1 = blue). FFA assigns each player a
        unique "team" 0-15, so the choice is gated on the gametype
        team_play flag, not getteam alone.

      gametype_base = 0x671340
      gametype_team_play_offset = 0x34
        Loaded game-variant base on the retail PC dedicated server
        (haloded.exe). Same base as gametype-vehicles.lua.
        team_play is 0 for FFA and 1 for teams. Community CE offset
        lists use a different address and must not be copied here.

      powerup_height = 2.5
        World units above the resolved checkpoint z. Explicit nil
        means default; 0 is a valid configured value.

      powerup_lifetime_ms = 1500
        How long each object lives before destroyobject, and the
        spam cooldown for that same player and next-checkpoint slot.
        Hitting a different next checkpoint while one drop is still
        alive is allowed. Explicit nil means default; 0 is valid.

      tag_resolve_delay_ms = 250
        One-shot delay after on_new_game before prefetching powerup
        tag ids, matching race-checkpoints.lua's deferred update
        window so gettagid sees a settled tag table.

      debug_log = false
        When true, logs every powerup spawn attempt, skip reason,
        and destroy.

      race_globals_address = 0x639FA0
      player_checkpoint_mask_offset = 0x44
      max_checkpoint_index = 32
        Retail PC dedicated-server binary constants (haloded.exe),
        found during the Ghidra investigation of
        ProcessRaceTrackFlagIndices / InitializeRaceEngine. Only
        override these for a different server build after confirming
        the layout.
]]

local CheckpointProgress = {}
CheckpointProgress.__index = CheckpointProgress

-- Retail PC dedicated-server binary constants (haloded.exe).
-- See race-checkpoints.lua and docs/MAX-RACE-CHECKPOINTS.md.
local DEFAULT_RACE_GLOBALS_ADDRESS = 0x639FA0
-- Per-player checkpoint-hit bitmask array, found via a reference SAPP
-- script (track-master.lua-sapp): each connected player has a DWORD at
-- race_globals_address + player*4 + this offset, with one bit set per
-- checkpoint_index that player has touched so far this lap -- same
-- underlying race_globals struct as the round-wide "does this checkpoint
-- exist at all" mask at offset 0, just a per-player view of it.
local DEFAULT_PLAYER_CHECKPOINT_MASK_OFFSET = 0x44
local DEFAULT_MAX_CHECKPOINT_INDEX = 0x20
local DEFAULT_POLL_INTERVAL_MS = 500

-- Temporary next-checkpoint powerup drop (opt-in via nav_points, or an
-- explicit resolve_checkpoint_position). Tag is team-based when team play
-- is on (red overshield / blue active camo); FFA always uses overshield.
local DEFAULT_POWERUP_TAG_CLASS = "eqip"
local DEFAULT_POWERUP_TAG_NAME_RED = "powerups\\over shield"
local DEFAULT_POWERUP_TAG_NAME_BLUE = "powerups\\active camouflage"
local DEFAULT_POWERUP_HEIGHT = 2.5
local DEFAULT_POWERUP_LIFETIME_MS = 1500
-- Matches race-checkpoints.lua's DEFAULT_FLAG_SPACING -- marker caret is
-- offset this far along point.facing from the raw nav point.
local DEFAULT_FLAG_SPACING = 1
-- Same delay race-checkpoints uses before its deferred rebuild -- gives
-- the tag table a tick to settle after OnNewGame before gettagid.
local DEFAULT_TAG_RESOLVE_DELAY_MS = 250
-- Ground probe for powerup spawn z (same rationale / tight window as
-- race-checkpoints.lua's clamp_above_ground -- avoid hitting a roof over
-- a doorway). Applied to the marker-center z *before* adding
-- powerup_height, so the drop still falls from above a valid floor.
local GROUND_PROBE_ABOVE = 1.0
local GROUND_PROBE_BELOW = 1.0
local GROUND_CLEARANCE = 0.15
-- Halo CE / HEK team_index: 0 = red, 1 = blue (same as player-spawns.lua).
-- In FFA, getteam is unique per player (0-15) -- not red/blue -- so camo
-- is only used when gametype team_play is on AND getteam == blue.
local TEAM_RED = 0
local TEAM_BLUE = 1
-- Retail PC (haloded.exe) loaded game-variant base and team_play byte.
-- Same base as gametype-vehicles.lua. Community CE offset lists use a
-- different address and must not be copied here.
local DEFAULT_GAMETYPE_BASE = 0x671340
local DEFAULT_GAMETYPE_TEAM_PLAY_OFFSET = 0x34
-- Sentinel key for powerup_active[player][slot] when next_index is nil
-- (lap complete -- next is "first checkpoint" via the resolve callback).
-- Can't use nil as a table key.
local POWERUP_SLOT_LAP_COMPLETE = -1

-- Return the cooldown-table key for a next-checkpoint index.
local function powerup_slot_key(next_index)
    if next_index == nil then
        return POWERUP_SLOT_LAP_COMPLETE
    end
    return next_index
end

-- createobject's respawn_time/do_respawn for TAG_EQIP: nil respawn_time
-- leaves the managed object's idle-decay unset (same rationale as
-- race-checkpoints.lua's health-pack markers) -- we destroy on our own
-- lifetime timer instead of relying on engine equipment decay.
local POWERUP_RESPAWN_TIME = nil
local POWERUP_DO_RESPAWN = false

-- Biped "current vehicle" object id -- 0xFFFFFFFF when on foot. Same
-- offset custom-vehicle-spawns.lua / sappPhasorCompat use.
local BIPED_VEHICLE_ID_OFFSET = 0x11C
local NONE_ID = 0xFFFFFFFF
-- Vehicle occupant object id for seat 0 (driver). Same offset used
-- by vehicle-portals.lua and the Rider Names reference scripts.
local VEHICLE_DRIVER_OBJECT_OFFSET = 0x324

-- Combine two integers with bitwise AND.
-- Implemented with arithmetic because bitwise operators are not
-- available in this Lua environment.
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

-- Find the lowest required checkpoint index the player has not hit yet.
local function find_next_checkpoint_index(round_mask, player_mask, max_checkpoint_index)
    for bit_index = 0, max_checkpoint_index - 1 do
        local bit_value = 2 ^ bit_index
        if bit_band(round_mask, bit_value) ~= 0 and bit_band(player_mask, bit_value) == 0 then
            return bit_index
        end
    end
    return nil
end

-- Trim leading and trailing whitespace.
local function trim(s)
    return s:match("^%s*(.-)%s*$")
end

-- Return whether the player is in a vehicle's driver seat.
--
-- Compares the biped's vehicle (+0x11C) against that vehicle's driver
-- occupant slot (+0x324). Same approach as vehicle-portals.lua.
local function is_driver(player)
    local ok, biped_id = pcall(getplayerobjectid, player)
    if not ok or not biped_id then
        return false
    end

    local biped = getobject(biped_id)
    if not biped then
        return false
    end

    local vehicle_id = readdword(biped + BIPED_VEHICLE_ID_OFFSET)
    if not vehicle_id or vehicle_id == NONE_ID then
        return false
    end

    local vehicle = getobject(vehicle_id)
    if not vehicle then
        return false
    end

    return readdword(vehicle + VEHICLE_DRIVER_OBJECT_OFFSET) == biped_id
end

local next_instance_id = 0

-- Create a checkpoint-progress instance.
function CheckpointProgress.new(config)
    assert(config, "CheckpointProgress.new requires a config table")
    assert(config.nav_points or type(config.resolve_checkpoint_name) == "function",
        "CheckpointProgress.new requires config.nav_points and/or config.resolve_checkpoint_name")

    next_instance_id = next_instance_id + 1
    local self = setmetatable({}, CheckpointProgress)

    self.nav_points = config.nav_points
    self.race_track = config.race_track
    if config.flag_spacing ~= nil then
        self.flag_spacing = config.flag_spacing
    else
        self.flag_spacing = DEFAULT_FLAG_SPACING
    end
    -- Custom resolvers override the built-in nav_points ones when set.
    self.resolve_checkpoint_name = config.resolve_checkpoint_name
    self.resolve_checkpoint_position = config.resolve_checkpoint_position
    if self.resolve_checkpoint_name then
        assert(type(self.resolve_checkpoint_name) == "function",
            "CheckpointProgress.new: resolve_checkpoint_name must be a function")
    end
    if self.resolve_checkpoint_position then
        assert(type(self.resolve_checkpoint_position) == "function",
            "CheckpointProgress.new: resolve_checkpoint_position must be a function")
    end
    -- Powerup drops: on by default whenever nav_points (or a custom
    -- position resolver) is available; set powerup_drops = false to keep
    -- chat announces without the temporary equipment.
    if config.powerup_drops ~= nil then
        self.powerup_drops = config.powerup_drops and true or false
    else
        self.powerup_drops = (self.nav_points ~= nil) or (self.resolve_checkpoint_position ~= nil)
    end

    if config.poll_interval_ms ~= nil then
        self.poll_interval_ms = config.poll_interval_ms
    else
        self.poll_interval_ms = DEFAULT_POLL_INTERVAL_MS
    end
    -- Opt-in, not opt-out: nil unless the consuming script explicitly sets
    -- it (e.g. next_chat_command = "nav"). See the file header.
    self.next_chat_command = config.next_chat_command
    self.powerup_tag_class = config.powerup_tag_class or DEFAULT_POWERUP_TAG_CLASS
    self.powerup_tag_name_red = config.powerup_tag_name_red or DEFAULT_POWERUP_TAG_NAME_RED
    self.powerup_tag_name_blue = config.powerup_tag_name_blue or DEFAULT_POWERUP_TAG_NAME_BLUE
    -- Explicit nil -> default; allow intentional 0 (unlike `or`).
    if config.powerup_height ~= nil then
        self.powerup_height = config.powerup_height
    else
        self.powerup_height = DEFAULT_POWERUP_HEIGHT
    end
    if config.powerup_lifetime_ms ~= nil then
        self.powerup_lifetime_ms = config.powerup_lifetime_ms
    else
        self.powerup_lifetime_ms = DEFAULT_POWERUP_LIFETIME_MS
    end
    if config.tag_resolve_delay_ms ~= nil then
        self.tag_resolve_delay_ms = config.tag_resolve_delay_ms
    else
        self.tag_resolve_delay_ms = DEFAULT_TAG_RESOLVE_DELAY_MS
    end
    self.debug_log = config.debug_log or false
    self.race_globals_address = config.race_globals_address or DEFAULT_RACE_GLOBALS_ADDRESS
    self.player_checkpoint_mask_offset = config.player_checkpoint_mask_offset or DEFAULT_PLAYER_CHECKPOINT_MASK_OFFSET
    self.max_checkpoint_index = config.max_checkpoint_index or DEFAULT_MAX_CHECKPOINT_INDEX
    self.gametype_base = config.gametype_base or DEFAULT_GAMETYPE_BASE
    self.gametype_team_play_offset = config.gametype_team_play_offset or DEFAULT_GAMETYPE_TEAM_PLAY_OFFSET

    self.player_masks = {} -- player -> last-seen checkpoint-hit bitmask
    self.timer_id = nil
    -- player -> { [slot_key] = { object_id, timer_id } }. slot_key is the
    -- next checkpoint_index (or POWERUP_SLOT_LAP_COMPLETE). One active
    -- drop/cooldown per player per next-checkpoint, so rapid hits that
    -- advance to different next CPs each get their own drop.
    self.powerup_active = {}
    -- object id -> true for every currently-tracked temporary drop.
    -- Flat set for OnObjectInteraction (same pattern as
    -- race-checkpoints.lua's health_pack_ids) so we can deny pickup
    -- without scanning powerup_active.
    self.powerup_ids = {}
    -- team -> resolved equipment tag id (red/blue). Cleared each round.
    self.powerup_tag_ids = {}

    -- Phasor identifies timers by global function name rather than a
    -- closure, so each instance needs its own trampoline.
    self._timer_fn = string.format("__CheckpointProgress_%d_Timer", next_instance_id)
    _G[self._timer_fn] = function() return self:_poll() end

    -- One-shot destroy trampoline: registertimer's third arg is
    -- { player, slot } for the drop that should end.
    self._powerup_destroy_fn = string.format("__CheckpointProgress_%d_PowerupDestroy", next_instance_id)
    _G[self._powerup_destroy_fn] = function(id, count, arg)
        -- from_timer=true: don't removetimer ourselves mid-callback.
        if arg then
            self:_finish_powerup(arg.player, arg.slot, true)
        end
        return false -- one-shot
    end

    -- Prefetch powerup tag ids after OnNewGame so gettagid runs against a
    -- settled tag table (same timing window as race-checkpoints' deferred
    -- rebuild). _ensure_powerup_tag still retries on demand if this misses.
    self._tag_resolve_fn = string.format("__CheckpointProgress_%d_TagResolve", next_instance_id)
    _G[self._tag_resolve_fn] = function()
        self:_prefetch_powerup_tags()
        return false -- one-shot
    end

    return self
end

-- Log a powerup-drop debug line when debug_log is enabled.
function CheckpointProgress:_debug(fmt, ...)
    if not self.debug_log then
        return
    end
    local ok, msg = pcall(string.format, fmt, ...)
    if not ok then
        msg = tostring(fmt)
    end
    pcall(hprintf, "[checkpoint-progress] " .. msg)
end

-- Resolve the nav_points entry for an engine checkpoint_index.
--
-- Prefers race_track.checkpoint_index_to_nav_index when a track was
-- passed and that index is mapped; otherwise falls back to sequential
-- assignment (index N -> nav_points[N+1]) so early-round hits still
-- resolve before the track's deferred rebuild fills the map.
-- nil checkpoint_index (lap complete) -> nav_points[1].
function CheckpointProgress:_nav_point_for_index(checkpoint_index)
    if not self.nav_points then
        return nil
    end
    if checkpoint_index == nil then
        return self.nav_points[1]
    end

    local nav_index
    if self.race_track and self.race_track.checkpoint_index_to_nav_index then
        nav_index = self.race_track.checkpoint_index_to_nav_index[checkpoint_index]
    end
    if not nav_index then
        nav_index = checkpoint_index + 1
    end
    return self.nav_points[nav_index]
end

-- Nudge z to sit just above the BSP surface under (x, y, z).
--
-- Same approach as race-checkpoints.lua. Leaves z untouched if
-- nothing usable is hit.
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

-- Return the display name for the player's next checkpoint.
function CheckpointProgress:_checkpoint_name(checkpoint_index)
    if self.resolve_checkpoint_name then
        return self.resolve_checkpoint_name(checkpoint_index)
    end
    local point = self:_nav_point_for_index(checkpoint_index)
    return point and point.name or nil
end

-- Return the world position for the next-checkpoint powerup.
--
-- Built-in spawn is at the visual marker center (flag-line midpoint /
-- caret tip): flag_spacing along point.facing, the same offset
-- race-checkpoints uses. Optional point.bearing only aims the caret
-- arms and does not shift this center.
-- Optional point.identifier_x/y/z (all three numbers) replaces that
-- center when this nav is the next required checkpoint.
function CheckpointProgress:_checkpoint_position(checkpoint_index)
    if self.resolve_checkpoint_position then
        return self.resolve_checkpoint_position(checkpoint_index)
    end
    local point = self:_nav_point_for_index(checkpoint_index)
    if not point or point.x == nil or point.y == nil or point.z == nil then
        return nil
    end
    local ix, iy, iz = point.identifier_x, point.identifier_y, point.identifier_z
    if type(ix) == "number" and type(iy) == "number" and type(iz) == "number" then
        return ix, iy, iz
    end
    local spacing = self.flag_spacing
    if self.race_track and self.race_track.flag_spacing ~= nil then
        spacing = self.race_track.flag_spacing
    end
    local facing = point.facing or 0
    return point.x + math.cos(facing) * spacing,
           point.y + math.sin(facing) * spacing,
           point.z
end

-- Tell the player their next required checkpoint by name.
function CheckpointProgress:_tell_next(player, round_mask, player_mask)
    -- Before the native checkpoint builder has run (e.g. a player joining
    -- during the brief on_new_game -> builder window, or a non-Race
    -- gametype where the mask stays 0), the round mask has nothing to say
    -- -- don't mislead the player with a guess.
    if round_mask == 0 then
        return
    end

    local next_index = find_next_checkpoint_index(round_mask, player_mask, self.max_checkpoint_index)
    local name = self:_checkpoint_name(next_index)
    if name then
        pcall(privatesay, player, string.format("Next checkpoint: %s", name))
    end
end

-- Return whether the loaded gametype has team play enabled.
-- Reads gametype_base + team_play_offset (0 = FFA, 1 = teams).
function CheckpointProgress:_is_team_play()
    local ok, value = pcall(readbyte, self.gametype_base + self.gametype_team_play_offset)
    if not ok or value == nil then
        -- Can't read the flag -- treat as teams so blue still gets camo
        -- when getteam is actually 0/1; FFA mis-reads are rarer for this
        -- project's race tracks than a false FFA forcing everyone OS.
        return true
    end
    return value ~= 0
end

-- Choose the powerup tag bucket for this player.
-- FFA (and anyone who isn't blue in a team game) -> red/overshield.
-- Blue in team play -> blue/camo.
function CheckpointProgress:_powerup_choice_for_player(player)
    if not self:_is_team_play() then
        return TEAM_RED, self.powerup_tag_name_red, "ffa"
    end
    local team_ok, team = pcall(getteam, player)
    if team_ok and team == TEAM_BLUE then
        return TEAM_BLUE, self.powerup_tag_name_blue, "blue"
    end
    return TEAM_RED, self.powerup_tag_name_red, "red"
end

-- Resolve and cache the equipment tag id for a red or blue bucket.
--
-- Cleared every on_new_game so a rebuilt tag table cannot leave a stale
-- id behind. Prefetched shortly after on_new_game via
-- _prefetch_powerup_tags; also safe to call on demand mid-round.
function CheckpointProgress:_ensure_powerup_tag(cache_key, tag_name)
    local cached = self.powerup_tag_ids[cache_key]
    if cached then
        return cached
    end
    local ok, tag_id = pcall(gettagid, self.powerup_tag_class, tag_name)
    if ok and tag_id then
        self.powerup_tag_ids[cache_key] = tag_id
        return tag_id
    end
    return nil
end

-- Prefetch both team powerup tags after the post-OnNewGame settle delay.
function CheckpointProgress:_prefetch_powerup_tags()
    if not self.powerup_drops then
        return
    end
    local red = self:_ensure_powerup_tag(TEAM_RED, self.powerup_tag_name_red)
    local blue = self:_ensure_powerup_tag(TEAM_BLUE, self.powerup_tag_name_blue)
    self:_debug(
        "tag prefetch: red=%s blue=%s",
        red and string.format("0x%X", red) or "nil",
        blue and string.format("0x%X", blue) or "nil"
    )
end

-- Destroy the still-living powerup for a player and slot.
--
-- Safe to call when nothing is active for that slot. Only destroyobject
-- when getobject still resolves that id -- if the object already
-- vanished, the slot may already have been recycled, and blindly
-- destroying would risk deleting an unrelated live object. Pickup is
-- blocked via on_object_interaction, so the normal path is still
-- "object present until we destroy it".
-- from_timer is true when invoked by the lifetime trampoline (skip
-- removetimer -- that timer is already firing).
function CheckpointProgress:_finish_powerup(player, slot, from_timer)
    local by_slot = self.powerup_active[player]
    if not by_slot then
        return
    end
    local active = by_slot[slot]
    if not active then
        return
    end

    if not from_timer and active.timer_id then
        pcall(removetimer, active.timer_id)
    end
    if active.object_id then
        local object_id = active.object_id
        self.powerup_ids[object_id] = nil
        local still_alive = getobject(object_id) ~= nil
        if still_alive then
            pcall(destroyobject, object_id)
            self:_debug(
                "player %d slot %s: destroyed powerup id 0x%X (from_timer=%s)",
                player, tostring(slot), object_id, tostring(from_timer)
            )
        else
            self:_debug(
                "player %d slot %s: powerup id 0x%X already gone, skip destroy (from_timer=%s)",
                player, tostring(slot), object_id, tostring(from_timer)
            )
        end
    end
    by_slot[slot] = nil
    if next(by_slot) == nil then
        self.powerup_active[player] = nil
    end
end

-- Clear every in-flight powerup for one player.
function CheckpointProgress:_finish_player_powerups(player)
    local by_slot = self.powerup_active[player]
    if not by_slot then
        return
    end
    -- Snapshot keys -- finishing mutates by_slot.
    local slots = {}
    for slot in pairs(by_slot) do
        slots[#slots + 1] = slot
    end
    for i = 1, #slots do
        self:_finish_powerup(player, slots[i], false)
    end
end

-- Clear every in-flight powerup.
function CheckpointProgress:_clear_all_powerups()
    -- Snapshot players -- finishing mutates powerup_active.
    local players = {}
    for player in pairs(self.powerup_active) do
        players[#players + 1] = player
    end
    for i = 1, #players do
        self:_finish_player_powerups(players[i])
    end
end

-- Spawn a short-lived powerup above the player's next checkpoint.
--
-- Used on a real checkpoint hit and on next_chat_command. Cooldown is
-- per player and next-checkpoint slot (powerup_lifetime_ms). A
-- same-slot re-request while the drop is still alive is skipped.
function CheckpointProgress:_try_spawn_next_powerup(player, round_mask, player_mask)
    if not self.powerup_drops then
        return
    end
    if round_mask == 0 then
        self:_debug("player %d: skip -- round_mask is 0", player)
        return
    end
    if not is_driver(player) then
        -- Extra detail so "on foot" vs "passenger/gunner" is obvious.
        local ok, biped_id = pcall(getplayerobjectid, player)
        local vehicle_id = nil
        if ok and biped_id then
            local biped = getobject(biped_id)
            if biped then
                vehicle_id = readdword(biped + BIPED_VEHICLE_ID_OFFSET)
                if vehicle_id == NONE_ID then
                    vehicle_id = nil
                end
            end
        end
        self:_debug(
            "player %d: skip -- not driver (biped=%s vehicle=%s)",
            player,
            biped_id and string.format("0x%X", biped_id) or "nil",
            vehicle_id and string.format("0x%X", vehicle_id) or "none"
        )
        return
    end

    local next_index = find_next_checkpoint_index(round_mask, player_mask, self.max_checkpoint_index)
    local slot = powerup_slot_key(next_index)

    -- Per player+next-checkpoint spam gate: only blocks a re-drop for the
    -- *same* next CP while that drop is still alive. A different next CP
    -- (fast consecutive hits) gets its own drop.
    local by_slot = self.powerup_active[player]
    if by_slot and by_slot[slot] then
        local active = by_slot[slot]
        self:_debug(
            "player %d: skip -- cooldown active for slot %s (object_id=%s)",
            player, tostring(slot),
            active.object_id and string.format("0x%X", active.object_id) or "nil"
        )
        return
    end

    local x, y, z = self:_checkpoint_position(next_index)
    if x == nil or y == nil or z == nil then
        self:_debug(
            "player %d: skip -- checkpoint position nil (next_index=%s)",
            player, tostring(next_index)
        )
        return
    end

    local cache_key, tag_name, mode = self:_powerup_choice_for_player(player)
    local tag_id = self:_ensure_powerup_tag(cache_key, tag_name)
    if not tag_id then
        self:_debug(
            "player %d: skip -- gettagid failed for mode=%s %s/%s",
            player, mode, tostring(self.powerup_tag_class), tostring(tag_name)
        )
        return
    end

    local spawn_z = clamp_above_ground(x, y, z) + self.powerup_height
    self:_debug(
        "player %d: spawning at (%.3f, %.3f, %.3f) next_index=%s slot=%s mode=%s tag=%s(0x%X)",
        player, x, y, spawn_z, tostring(next_index), tostring(slot),
        mode, tag_name, tag_id
    )
    local ok, object_id = pcall(
        createobject, tag_id, 0,
        POWERUP_RESPAWN_TIME, POWERUP_DO_RESPAWN,
        x, y, spawn_z
    )
    if not ok or not object_id then
        self:_debug(
            "player %d: createobject failed (ok=%s err_or_id=%s)",
            player, tostring(ok), tostring(object_id)
        )
        return
    end

    -- Reserve the cooldown slot before arming the timer so a re-entrant
    -- poll can't double-spawn if createobject somehow re-entered us.
    if not self.powerup_active[player] then
        self.powerup_active[player] = {}
    end
    self.powerup_ids[object_id] = true
    self.powerup_active[player][slot] = { object_id = object_id, timer_id = nil }
    local timer_arg = { player = player, slot = slot }
    local timer_id = registertimer(self.powerup_lifetime_ms, self._powerup_destroy_fn, timer_arg)
    -- If registertimer somehow failed, destroy immediately rather than
    -- leave an orphaned object and a stuck cooldown.
    if not timer_id then
        self:_debug(
            "player %d slot %s: registertimer failed; destroying orphan 0x%X",
            player, tostring(slot), object_id
        )
        self.powerup_ids[object_id] = nil
        if getobject(object_id) then
            pcall(destroyobject, object_id)
        end
        self.powerup_active[player][slot] = nil
        if next(self.powerup_active[player]) == nil then
            self.powerup_active[player] = nil
        end
        return
    end
    self.powerup_active[player][slot].timer_id = timer_id
    self:_debug(
        "player %d: spawned powerup id 0x%X slot=%s timer=%s lifetime_ms=%d",
        player, object_id, tostring(slot), tostring(timer_id), self.powerup_lifetime_ms
    )
end

-- Poll each connected player's checkpoint-hit mask.
--
-- Fires on any change, not just a growing popcount. Hitting the last
-- checkpoint of a lap makes the engine reset the player's mask (typically
-- to 0) almost immediately to start the next lap, so that transition
-- looks like a decrease by the time this next polls. Gating on growth
-- alone would swallow the lap-complete announcement.
-- find_next_checkpoint_index already resolves the right name regardless
-- of which direction the mask moved.
function CheckpointProgress:_poll() 
    local round_mask = readdword(self.race_globals_address)

    for player = 0, 15 do
        if getplayer(player) and getplayerobject(player) then
            local ok, mask = pcall(readdword, self.race_globals_address + player * 4 + self.player_checkpoint_mask_offset)
            if ok then
                local previous_mask = self.player_masks[player] or 0
                if mask ~= previous_mask then
                    self:_debug(
                        "player %d: mask change 0x%X -> 0x%X (round_mask=0x%X)",
                        player, previous_mask, mask, round_mask
                    )
                    self:_tell_next(player, round_mask, mask)
                    -- Real checkpoint hit (join is chat-only; "nav" also
                    -- drops via on_server_chat).
                    self:_try_spawn_next_powerup(player, round_mask, mask)
                    self.player_masks[player] = mask
                end
            end
        end
    end

    return true -- keep renewing
end

-- Round-scoped: (re)started in on_script_load (covers the script loading
-- mid-round) and on_new_game (re-arms for each new round after
-- on_game_end stops it), stopped in on_game_end and on_script_unload -- no
-- point polling over the post-game carnage report / map-vote screen.
function CheckpointProgress:_start()
    if self.timer_id then
        removetimer(self.timer_id)
    end
    self.timer_id = registertimer(self.poll_interval_ms, self._timer_fn)
end

function CheckpointProgress:_stop()
    if self.timer_id then
        removetimer(self.timer_id)
        self.timer_id = nil
    end
    self:_clear_all_powerups()
end

-- Called from the consuming script's OnScriptLoad.
function CheckpointProgress:on_script_load()
    self:_start()
end

-- Called from the consuming script's OnScriptUnload.
function CheckpointProgress:on_script_unload()
    self:_stop()
end

-- Called from the consuming script's OnGameEnd.
function CheckpointProgress:on_game_end(stage)
    self:_stop()
end

-- Called from the consuming script's OnPlayerJoin.
--
-- Tell them their first required checkpoint so they are not left
-- guessing where to go.
function CheckpointProgress:on_player_join(player)
    local round_mask = readdword(self.race_globals_address)
    local ok, mask = pcall(readdword, self.race_globals_address + player * 4 + self.player_checkpoint_mask_offset)
    if ok then
        self.player_masks[player] = mask -- seed it, so the next poll compares against this, not 0
        self:_tell_next(player, round_mask, mask)
    end
end

-- Called from the consuming script's OnServerChat.
--
-- Intercepts the on-demand next-checkpoint chat command and hides it
-- from chat. Everything else passes through unmodified (nil return).
-- A no-op if next_chat_command is not configured.
--
-- Repeats the next-checkpoint chat line and, if they are driving,
-- drops the powerup identifier at that next checkpoint (same path as
-- a real hit, including the per-slot cooldown).
--
-- Reads round_mask/player_mask fresh rather than reusing player_masks:
-- that cache is only as current as the last poll_interval_ms tick, and
-- a player typing this expects the actual right-now answer. Does not
-- touch player_masks, so it has no effect on _poll's change detection.
function CheckpointProgress:on_server_chat(player, chat_type, message)
    if not player or not self.next_chat_command then
        return
    end

    if trim(message):lower() ~= self.next_chat_command then
        return
    end

    local round_mask = readdword(self.race_globals_address)
    local ok, mask = pcall(readdword, self.race_globals_address + player * 4 + self.player_checkpoint_mask_offset)
    if ok then
        self:_tell_next(player, round_mask, mask)
        self:_try_spawn_next_powerup(player, round_mask, mask)
    end

    return false -- it's a command, not a real chat message -- hide it
end

-- Called from the consuming script's OnPlayerLeave.
--
-- Drop their stored checkpoint-hit mask so a later player reusing this
-- slot does not inherit a stale comparison value.
function CheckpointProgress:on_player_leave(player)
    self.player_masks[player] = nil
    self:_finish_player_powerups(player)
end

-- Called from the consuming script's OnObjectInteraction.
--
-- Block picking up any of this module's currently-tracked temporary
-- drops (visual hints, not gameplay pickups -- same rationale as
-- race-checkpoints.lua's marker deny). nil for everything else so
-- other handlers can still run.
function CheckpointProgress:on_object_interaction(player, objid, mapid)
    if objid and self.powerup_ids[objid] then
        return false
    end
end

-- Called from the consuming script's OnNewGame.
--
-- Reset per-round tracking and re-arm the poll timer (on_game_end
-- stopped it).
function CheckpointProgress:on_new_game(map)
    self.player_masks = {} -- last round's masks don't apply to this one
    self:_clear_all_powerups()
    self.powerup_ids = {} -- belt-and-braces; _clear_all_powerups already untracks
    self.powerup_tag_ids = {} -- tag table may have been rebuilt
    if self.powerup_drops then
        registertimer(self.tag_resolve_delay_ms, self._tag_resolve_fn)
    end
    self:_start() -- re-arm for this round; on_game_end stopped the last one
end

return CheckpointProgress
