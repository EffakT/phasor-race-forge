--[[
    custom-vehicle-spawns.lua - reusable Phasor createobject vehicle-pad module

    Spawns vehicle objects directly with createobject, bypassing the
    scenario tag's vehicles reflexive.

    Use this when a map has no native vehicle placements, or not
    enough of them. BoardingAction is the motivating case: its
    vehicles reflexive is empty, so vehicle-spawns.lua and
    gametype-vehicles.lua have nothing to relocate or stamp.

    For maps that already have native placements, prefer
    gametype-vehicles.lua for type and quantity, and
    vehicle-spawns.lua for relocation. Those integrate with Race's
    own spawn logic. This module does not.

    This is a MODULE, not a standalone Phasor script. It does not
    define GetRequiredVersion() or OnScriptLoad(), so Phasor will not
    load it directly.

    HOW TO IMPORT
    =============

    See race-checkpoints.lua for why dofile() and getprofilepath() are
    used to load modules:

        local CustomVehicleSpawns = dofile(
            getprofilepath() .. "scripts\\modules\\custom-vehicle-spawns.lua"
        )

        local vehicles = CustomVehicleSpawns.new({
            points = {
                {tag_name = "vehicles\\warthog\\mp_warthog", x = 100.5, y = -174.0, z = 0.74},
                {tag_name = "vehicles\\warthog\\mp_warthog", x = 49.6, y = -66.1, z = 0.85},
            },
        })

        function GetRequiredVersion() return 200 end
        function OnNewGame(map)
            vehicles:on_new_game(map)
        end
        function OnScriptUnload()
            vehicles:on_script_unload()
        end

    OnScriptUnload cancels the deferred-apply and respawn-poll
    timers and clears their global trampolines. Wire it whenever the
    script can unload without a process exit.

    See ba-track-1.lua for a complete BoardingAction example.


    CONFIGURATION
    =============

    Required:

      points
        List of vehicles to spawn, each
        {tag_name, x, y, z, yaw, respawn_time, tag_class}.

        tag_name is the full tag path, for example
        "vehicles\\warthog\\mp_warthog". It does not need to be in
        the map's vehicle_palette.

        x, y, z are the pad coordinates.

        yaw is optional, in radians. Forward is (cos(yaw), sin(yaw),
        0). Omit it to leave the engine's default orientation.

        tag_class defaults to "vehi".

        respawn_time is an optional per-point override of the
        gametype vehicle-respawn delay, in seconds. That delay is
        how long this module waits while the vehicle is idle and
        away from its pad before moving the same object back.

    Optional:

      update_delay_ms = 250
        Deferred past OnNewGame so gettagid resolves against a
        settled tag table.

      respawn_poll_interval_ms = 2000
        How often idle vehicles are returned to their pads, and
        exploded (missing) slots are recreated.

      debug_log = false
        Logs each spawn attempt.


    IDLE RETURN
    ===========

    Lua owns idle return. Do not destroy idle vehicles from Lua or
    from Phasor.

    destroyobject is the native object delete. Live testing and a
    Ghidra look at FUN_0056d400 showed Race can cache a vehicle
    ident and later walk it without a salt check, which produced a
    client access violation. Who calls destroy does not matter.

    createobject is Phasor's seven-argument form: tag_id, parent,
    respawnTime, do_respawn, x, y, z. Slot 3 must be a number. nil
    and false are type errors. 0 is a real expire of 0 seconds and
    snaps idle vehicles home every tick when do_respawn is true.

    This module passes a one-week expire so VehicleRespawnCheck does
    not fire during a round, and do_respawn=true so a native recycle
    (same ident) remains the fallback. Lua still returns idle
    vehicles on the gametype timer. Never pass do_respawn=false for
    idle vehicles; that path is destroyobject.

    respawn_time is still the loaded gametype's vehicle respawn
    (GAMETYPE_BASE+0x68, ticks / 30), used only as the Lua idle
    delay. A per-point respawn_time still overrides it.

    Exploded vehicles are gone. The poll recreates those as a new
    ident.


    FACING CONTROL
    ==============

    createobject has no rotation parameter. Facing is written
    afterward to the live object's forward vector at +0x74 / +0x78 /
    +0x7C: (cos(yaw), sin(yaw), 0). Always level; there is no
    pitch or roll. The write happens after each createobject, and
    again when Lua moves an idle vehicle back to its pad.

    Only the forward vector is written. The vector immediately after
    it is left untouched.

    If Phasor recycles the vehicle, facing resets to the
    capture-at-create rotation. restore_yaw_at_pad rewrites it at
    the pad, only while empty, and only when facing is actually
    wrong.


    CAVEATS
    =======

    These vehicles have no team. Group pads with comments in the
    caller's list if you want a red row and a blue row. The module
    treats every point the same.

    They exist outside Race's vehicle-spawn decision logic.
    gametype-vehicles.lua counts are ignored. If that module is also
    active on a map with no native placements, set every count to 0
    there so it is clear where the fleet comes from.

    Halo's object table is a single 2048-slot array for every live
    world object. This module cannot know how much room is left.
    If vehicles stop spawning or clients fail to join, check other
    object-creating config first (player bipeds, checkpoint markers,
    portals). Pair this module with object-table.lua to watch the
    count.

    Occupied vehicles are never destroyed. spawn_point leaves a
    previous object in place if a player is riding in it. Destroying
    a vehicle out from under its occupant leaves a dangling seat
    reference.

    Cross-round cleanup still destroys the previous round's object
    (if unoccupied) before creating a fresh one. Within a round,
    idle vehicles are moved back in place. createobject is used
    again only when the ident is actually gone.
]]

local CustomVehicleSpawns = {}
CustomVehicleSpawns.__index = CustomVehicleSpawns

local DEFAULT_TAG_CLASS = "vehi"
local DEFAULT_RESPAWN_TIME = 30
local DEFAULT_UPDATE_DELAY_MS = 250
local DEFAULT_RESPAWN_POLL_INTERVAL_MS = 2000
local GAME_TICKS_PER_SECOND = 30
-- Slot 3 must be a number. 0 expires immediately; nil/false are type
-- errors. One week so VehicleRespawnCheck never fires in a real round.
local PHASOR_NO_EXPIRE_SECONDS = 7 * 24 * 60 * 60

-- Idle return is "away from the pad". Don't start the timer for a hog
-- sitting on spawn, even if empty.
local SPAWN_RETURN_DIST_SQ = 16 -- 4 world units squared
local YAW_FORWARD_EPSILON_SQ = 0.0025

-- Retail PC (haloded.exe) loaded game-variant base. Same address as
-- gametype-vehicles.lua. Field +0x68 is vehicle respawn time in ticks.
-- Community CE offset lists use a different base and must not be copied
-- here.
local GAMETYPE_BASE = 0x671340
local GAMETYPE_VEHICLE_RESPAWN_TIME_OFFSET = 0x68

-- Biped "current vehicle" object id. 0xFFFFFFFF when on foot. Same
-- offset used by sappPhasorCompat.lua's isinvehicle/getVehicleObj.
local VEHICLE_SEAT_OFFSET = 0x11C
local NONE_ID = 0xFFFFFFFF
local MAX_PLAYERS = 16

-- Object forward vector (x, y, z) at +0x74. Applies to every object
-- type. Only this field is written; the vector immediately after it
-- is left untouched. See FACING CONTROL in the file header.
local OBJECT_FORWARD_OFFSET = 0x74
local OBJECT_POSITION_OFFSET = 0x5C
local OBJECT_VELOCITY_OFFSET = 0x68

local next_instance_id = 0

-- Return the vehicle object id a player is currently riding in.
--
-- pcall-guarded throughout. getplayerobjectid asserts on an invalid
-- player id rather than returning nil (per sappPhasorCompat.lua), and
-- looping every player slot 0-15 necessarily hits empty ones.
local function get_player_vehicle_id(player_id)
    local ok, player_object_id = pcall(getplayerobjectid, player_id)
    if not ok or not player_object_id then
        return nil
    end
    local player_object = getobject(player_object_id)
    if not player_object then
        return nil
    end
    local vehicle_id = readdword(player_object + VEHICLE_SEAT_OFFSET)
    if vehicle_id == NONE_ID then
        return nil
    end
    return vehicle_id
end

-- Return whether any connected player is riding in this object.
-- Used to refuse destroying a vehicle out from under its occupant.
local function is_object_occupied(object_id)
    for player_id = 0, MAX_PLAYERS - 1 do
        if get_player_vehicle_id(player_id) == object_id then
            return true
        end
    end
    return false
end

-- Set a live object's heading (yaw only, always level).
-- pcall-guarded like every other write against a volatile, freshly
-- created object id. See FACING CONTROL in the file header.
local function set_object_yaw(object_id, yaw)
    local object = getobject(object_id)
    if not object then
        return false
    end
    local ok = pcall(function()
        writefloat(object + OBJECT_FORWARD_OFFSET, math.cos(yaw))
        writefloat(object + OBJECT_FORWARD_OFFSET + 0x4, math.sin(yaw))
        writefloat(object + OBJECT_FORWARD_OFFSET + 0x8, 0.0)
    end)
    return ok
end

-- Return whether the object is still near its pad.
local function is_at_spawn(object, point)
    local ok, at_pad = pcall(function()
        local dx = readfloat(object + OBJECT_POSITION_OFFSET) - point.x
        local dy = readfloat(object + OBJECT_POSITION_OFFSET + 0x4) - point.y
        local dz = readfloat(object + OBJECT_POSITION_OFFSET + 0x8) - point.z
        return (dx * dx + dy * dy + dz * dz) <= SPAWN_RETURN_DIST_SQ
    end)
    return ok and at_pad == true
end

-- Move the same object back to its pad. Not destroyobject -- see IDLE RETURN.
local function return_to_pad(object_id, point, label, debug_log)
    if is_object_occupied(object_id) then
        return false
    end
    local object = getobject(object_id)
    if not object then
        return false
    end
    local ok = pcall(movobjectcoords, object_id, point.x, point.y, point.z)
    if not ok then
        return false
    end
    pcall(function()
        writefloat(object + OBJECT_VELOCITY_OFFSET, 0)
        writefloat(object + OBJECT_VELOCITY_OFFSET + 0x4, 0)
        writefloat(object + OBJECT_VELOCITY_OFFSET + 0x8, 0)
    end)
    if point.yaw then
        set_object_yaw(object_id, point.yaw)
    end
    if debug_log then
        hprintf(string.format(
            "[custom-vehicle-spawns] %s: returned idle \"%s\" to pad (id=0x%X).",
            label, point.tag_name, object_id
        ))
    end
    return true
end

-- Restore facing if a native recycle reset it at the pad.
-- Fix only at the pad, only while empty, only when facing is actually
-- wrong.
local function restore_yaw_at_pad(object_id, point)
    if not point.yaw or is_object_occupied(object_id) then
        return
    end
    local object = getobject(object_id)
    if not object or not is_at_spawn(object, point) then
        return
    end
    local ok, matches = pcall(function()
        local dx = readfloat(object + OBJECT_FORWARD_OFFSET) - math.cos(point.yaw)
        local dy = readfloat(object + OBJECT_FORWARD_OFFSET + 0x4) - math.sin(point.yaw)
        return (dx * dx + dy * dy) <= YAW_FORWARD_EPSILON_SQ
    end)
    if ok and matches then
        return
    end
    set_object_yaw(object_id, point.yaw)
end

-- Return whether a previously spawned object is still in the table.
-- pcall-guarded: a stale id after native destroy should not raise.
local function object_still_exists(object_id)
    if not object_id then
        return false
    end
    local ok, object = pcall(getobject, object_id)
    return ok and object ~= nil
end

-- Read the loaded gametype vehicle respawn delay, in seconds.
-- Dword at GAMETYPE_BASE+0x68 is ticks (1 sec = 30). See IDLE RETURN.
local function gametype_vehicle_respawn_seconds()
    local ok, ticks = pcall(readdword, GAMETYPE_BASE + GAMETYPE_VEHICLE_RESPAWN_TIME_OFFSET)
    if not ok or type(ticks) ~= "number" or ticks < 0 then
        return DEFAULT_RESPAWN_TIME
    end
    
    return ticks / GAME_TICKS_PER_SECOND
end

-- Create a custom-vehicle-spawns instance.
function CustomVehicleSpawns.new(config)
    assert(config and config.points and config.points[1],
        "CustomVehicleSpawns.new requires config.points (a non-empty list)")

    next_instance_id = next_instance_id + 1
    local self = setmetatable({}, CustomVehicleSpawns)

    self.points = config.points
    self.update_delay_ms = config.update_delay_ms or DEFAULT_UPDATE_DELAY_MS
    self.respawn_poll_interval_ms = config.respawn_poll_interval_ms or DEFAULT_RESPAWN_POLL_INTERVAL_MS
    self.debug_log = config.debug_log or false

    -- Same indices as points -- last round's object ids, so _apply can
    -- destroy them before creating this round's.
    self.spawned_ids = {}
    -- Same indices as points -- os.time() when the hog first went idle
    -- away from its pad, or nil if occupied / on pad.
    self.idle_since = {}

    self._deferred_update_fn = string.format("__CustomVehicleSpawns_%d_DeferredUpdate", next_instance_id)
    _G[self._deferred_update_fn] = function() return self:_deferred_apply() end
    self._deferred_timer_id = nil

    -- Renewing poll: Lua idle-return to pad; recreate wrecks.
    -- Stopped on NewGame until _apply re-arms, and on unload.
    self._respawn_poll_timer_id = nil
    self._respawn_poll_fn = string.format("__CustomVehicleSpawns_%d_RespawnPoll", next_instance_id)
    _G[self._respawn_poll_fn] = function() return self:_poll_respawn() end

    return self
end

-- Cancel the renewing respawn-poll timer if one is armed.
-- Safe to call when none is running. Leaves the _G trampoline in place
-- so a later _apply can re-register (cleared only in on_script_unload).
function CustomVehicleSpawns:_stop_respawn_poll()
    if self._respawn_poll_timer_id then
        removetimer(self._respawn_poll_timer_id)
        self._respawn_poll_timer_id = nil
    end
end

-- Cancel a pending one-shot deferred apply.
function CustomVehicleSpawns:_stop_deferred()
    if self._deferred_timer_id then
        removetimer(self._deferred_timer_id)
        self._deferred_timer_id = nil
    end
end

-- Spawn one configured vehicle.
--
-- If previous_id is set (round apply), that object is destroyed first
-- unless occupied -- then this point is skipped and previous_id is
-- returned unchanged. Poll recreate of a missing slot passes nil.
-- Never raises -- createobject and destroyobject are both
-- pcall-guarded (a tag id can go stale at endgame -> newgame, and
-- createobject raises on an invalid tag id rather than returning nil).
local function spawn_point(point, previous_id, default_respawn_time, label, debug_log)
    if previous_id then
        if is_object_occupied(previous_id) then
            if debug_log then
                hprintf(string.format(
                    "[custom-vehicle-spawns] %s: occupied, leaving existing vehicle in place.",
                    label
                ))
            end
            return previous_id
        end
        pcall(destroyobject, previous_id)
    end

    local tag_id = gettagid(point.tag_class or DEFAULT_TAG_CLASS, point.tag_name)
    if not tag_id or tag_id == 0 then
        hprintf(string.format(
            "[custom-vehicle-spawns] WARNING: %s: could not resolve tag %s \"%s\", skipped.",
            label, point.tag_class or DEFAULT_TAG_CLASS, tostring(point.tag_name)
        ))
        return nil
    end

    -- Week-long number + do_respawn=true. See IDLE RETURN.
    local ok, id = pcall(
        createobject, tag_id, 0, PHASOR_NO_EXPIRE_SECONDS, true,
        point.x, point.y, point.z
    )

    if not ok then
        hprintf(string.format(
            "[custom-vehicle-spawns] WARNING: %s: createobject failed for \"%s\": %s",
            label, point.tag_name, tostring(id)
        ))
        return nil
    end
    if not id then
        hprintf(string.format(
            "[custom-vehicle-spawns] WARNING: %s: createobject returned nil for \"%s\".",
            label, point.tag_name
        ))
        return nil
    end

    if point.yaw then
        local yaw_ok = set_object_yaw(id, point.yaw)
        if not yaw_ok and debug_log then
            hprintf(string.format(
                "[custom-vehicle-spawns] %s: WARNING: failed to set yaw on \"%s\".",
                label, point.tag_name
            ))
        end
    end

    if debug_log then
        hprintf(string.format(
            "[custom-vehicle-spawns] %s: spawned \"%s\" (tag_id=0x%X) at (%.3f, %.3f, %.3f) id=0x%X, yaw=%s",
            label, point.tag_name, tag_id, point.x, point.y, point.z, id, tostring(point.yaw)
        ))
    end

    return id
end

-- Spawn every configured point and return how many succeeded.
local function spawn_all(points, spawned_ids, default_respawn_time, debug_log)
    local succeeded = 0
    for i, point in ipairs(points) do
        local id = spawn_point(
            point, spawned_ids[i], default_respawn_time,
            string.format("#%d", i), debug_log
        )
        spawned_ids[i] = id
        if id then
            succeeded = succeeded + 1
        end
    end
    return succeeded
end

-- Spawn this round's vehicles in one pass.
--
-- Initial spawn is one synchronous pass. If vehicles fail to appear,
-- check total object count first -- see CAVEATS in the file header.
function CustomVehicleSpawns:_apply()
    self.idle_since = {}
    local respawn_time = gametype_vehicle_respawn_seconds()
    local succeeded = spawn_all(
        self.points, self.spawned_ids, respawn_time, self.debug_log
    )

    hprintf(string.format(
        "[custom-vehicle-spawns] spawned %d/%d configured vehicle(s).",
        succeeded, #self.points
    ))
    if self.debug_log then
        hprintf(string.format(
            "[custom-vehicle-spawns] Lua idle-return after %.3f seconds.",
            respawn_time
        ))
    end

    -- Re-arm after every apply (NewGame stops the poll first).
    if not self._respawn_poll_timer_id then
        self._respawn_poll_timer_id = registertimer(self.respawn_poll_interval_ms, self._respawn_poll_fn)
    end
end

-- Return idle vehicles to their pads and recreate missing ones.
-- Occupied vehicles are left alone.
local function poll_vehicles(points, spawned_ids, idle_since, default_respawn_time, debug_log)
    local now = os.time()
    for i, point in ipairs(points) do
        local label = string.format("#%d", i)
        local id = spawned_ids[i]
        if not object_still_exists(id) then
            idle_since[i] = nil
            spawned_ids[i] = spawn_point(
                point, nil, default_respawn_time, label, debug_log
            )
        elseif is_object_occupied(id) then
            idle_since[i] = nil
        else
            local object = getobject(id)
            if object and is_at_spawn(object, point) then
                idle_since[i] = nil
                restore_yaw_at_pad(id, point)
            else
                if not idle_since[i] then
                    idle_since[i] = now
                end
                local wait = point.respawn_time or default_respawn_time
                if (now - idle_since[i]) >= wait then
                    if return_to_pad(id, point, label, debug_log) then
                        idle_since[i] = nil
                    end
                end
            end
        end
    end
end

-- Return idle vehicles to their pads and recreate wrecks.
--
-- pcall-guarded so a stale id at a round boundary cannot disable this
-- timer for the rest of the process (Phasor ignores a callback that
-- ever throws).
function CustomVehicleSpawns:_poll_respawn()
    local ok, err = pcall(function()
        poll_vehicles(
            self.points, self.spawned_ids, self.idle_since,
            gametype_vehicle_respawn_seconds(), self.debug_log
        )
    end)
    if not ok then
        hprintf("[custom-vehicle-spawns] _poll_respawn error (recovered): " .. tostring(err))
    end
    return true
end

-- Apply the spawn once the round's tag table has settled.
function CustomVehicleSpawns:_deferred_apply()
    self._deferred_timer_id = nil
    self:_apply()
    return false
end

-- Called from the consuming script's OnNewGame.
--
-- Cancel any still-pending deferred apply first so rapid NewGames
-- cannot stack one-shots.
function CustomVehicleSpawns:on_new_game(map)
    self:_stop_deferred()
    self:_stop_respawn_poll()
    self._deferred_timer_id = registertimer(self.update_delay_ms, self._deferred_update_fn)
end

-- Called from the consuming script's OnScriptUnload.
--
-- Stop deferred-apply and respawn-poll timers and clear their _G
-- trampolines so nothing keeps firing after unload.
function CustomVehicleSpawns:on_script_unload()
    self:_stop_deferred()
    self:_stop_respawn_poll()
    if self._deferred_update_fn then
        _G[self._deferred_update_fn] = nil
    end
    if self._respawn_poll_fn then
        _G[self._respawn_poll_fn] = nil
    end
end

return CustomVehicleSpawns
