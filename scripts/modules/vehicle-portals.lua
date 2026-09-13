--[[
    vehicle-portals.lua - reusable Phasor vehicle portal module

    Teleports a whole vehicle when its trigger seat enters a portal
    sphere. Native Halo teleporters only move the player's biped and
    leave the vehicle behind. This module moves the vehicle itself,
    so every occupant travels with it.

    Only three vehicle types are recognized, and only from the driver
    seat:

      - vehicles\warthog\mp_warthog
      - vehicles\rwarthog\rwarthog
      - vehicles\ghost\ghost_mp

    Seat numbers follow the same convention as custom-vehicle-spawns.lua:
    0 is the driver, 1 is the passenger, and 2 is the gunner. Extra
    vehicles can be added to VEHICLE_SEATS in this file. The list is
    not configurable at instance creation.

    Seat occupancy is read from the vehicle on every OnClientUpdate.
    The module does not keep a player-to-seat table. A player can
    appear in more than one seat reference, so a stored per-player
    seat value is not a reliable picture of the vehicle.

    On each tick, for the player's current vehicle:

      player biped +0x11C
          |
          v
      vehicle object
          |
          +-- +0x324  driver object
          +-- +0x328  gunner object
          +-- +0x32C  passenger object
                          |
                          v
                  occupant object +0xC0
                          |
                          v
                    native PlayerId

    Occupant object +0xC0 has been live-tested in this layout as the
    zero-based PlayerId. It must not be passed through a SAPP-style
    resolveplayer() helper.

    OnVehicleEntry and OnVehicleEject are not required.

    Sphere checks use getobjectcoords(vehicle_id), the same vehicle
    center used by vehicle-flingers.lua. A small radius (ba-track-1.lua
    uses 1.2) is the vehicle's center, not the driver's biped.

    vehicle_seats_by_tag is rebuilt about update_delay_ms after
    OnNewGame so gettagid() sees a settled tag table. Until then
    required_seat is nil and portals do not fire. Players can still
    enter Warthogs and Ghosts immediately; seating is native and this
    delay does not block it. A failed gettagid() is always logged.

    This is a MODULE, not a standalone Phasor script. It does not
    define GetRequiredVersion() or OnScriptLoad(), so Phasor will not
    load it directly.

    HOW TO IMPORT
    =============

        local VehiclePortals = dofile(
            getprofilepath() .. "scripts\\modules\\vehicle-portals.lua"
        )

        local vehicle_portals = VehiclePortals.new({
            portals = {
                {origin_x = -14.780, origin_y = 47.940, origin_z = 63.211,
                 radius = 1.2,
                 dest_x = 34.508, dest_y = 48.118, dest_z = 64.211},
            },
        })

        function GetRequiredVersion() return 200 end
        function OnNewGame(map)
            vehicle_portals:on_new_game(map)
        end
        function OnClientUpdate(player)
            vehicle_portals:on_client_update(player)
        end
        function OnObjectInteraction(player, objid, mapid)
            return vehicle_portals:on_object_interaction(player, objid, mapid)
        end

    OnNewGame and OnClientUpdate are required. OnObjectInteraction
    denies pickup of the directional T markers and is a no-op when
    markers is off. OnPlayerLeave can be wired; it currently has no
    player-specific state to clear.

    See ba-track-1.lua for the complete BoardingAction example.


    CONFIGURATION
    =============

    Required:

      portals
        Ordered list of portal definitions. Each entry needs numeric
        origin_x, origin_y, origin_z, radius, dest_x, dest_y, and
        dest_z.

        facing is optional, in radians. It orients the track-marker T
        only. It does not rotate the teleported vehicle.

    Optional:

      teleport_cooldown_seconds = 3
        Per-vehicle cooldown after a successful teleport, keyed by
        vehicle_id. Explicit nil uses the default. 0 disables the
        cooldown.

      update_delay_ms = 250
        Delay after OnNewGame before tag resolve and marker spawn.

      markers = true
        Spawn a directional T of health-pack markers at each origin,
        plus a pack at the destination. Pickup is blocked through
        on_object_interaction, the same way race-checkpoints.lua
        blocks its nav markers. Set false to skip the markers.

      debug_marker_poll_interval_ms = 2000
      debug_marker_max_retry_interval_ms = 60000
      debug_marker_drift_tolerance = 1.0
        Marker respawn tuning. Only used when markers is on.

      debug_log = false
        Logs teleports and, at a throttled interval, in-range
        diagnostics for players who are in a supported vehicle.


    MEMORY LAYOUT
    =============

    These offsets have been live-tested on the retail PC dedicated
    server:

      biped +0x11C     current vehicle object id
      object +0x0      tag / map id (used for the vehicle type)
      vehicle +0x324   driver object id
      vehicle +0x328   gunner object id
      vehicle +0x32C   passenger object id
      occupant +0xC0   native zero-based PlayerId

    The old vehicle tag offset at +0x31C was live-tested and returned
    unused values, so +0x0 is used instead.
]]

local VehiclePortals = {}
VehiclePortals.__index = VehiclePortals

local DEFAULT_UPDATE_DELAY_MS = 250
local DEFAULT_TELEPORT_COOLDOWN_SECONDS = 3
local NONE_ID = 0xFFFFFFFF

local DEFAULT_DEBUG_MARKER_POLL_INTERVAL_MS = 2000
local DEFAULT_DEBUG_MARKER_MAX_RETRY_INTERVAL_MS = 60000
local DEFAULT_DEBUG_MARKER_DRIFT_TOLERANCE = 1.0

-- Supported vehicle tag paths and their trigger seats.
--
-- 0 = driver
-- 1 = passenger
-- 2 = gunner
local VEHICLE_SEATS = {
    {tag_name = "vehicles\\warthog\\mp_warthog", seat = 0},
    {tag_name = "vehicles\\rwarthog\\rwarthog",  seat = 0},
    {tag_name = "vehicles\\ghost\\ghost_mp",  seat = 0},
}

-- On a biped: current vehicle object id.
local VEHICLE_ID_OFFSET = 0x11C

-- On any object (generic object header): its own tag id / map id.
local VEHICLE_TAG_OFFSET = 0x0

-- Vehicle occupant object offsets. Live-tested on this server layout.
local DRIVER_OBJECT_OFFSET = 0x324
local GUNNER_OBJECT_OFFSET = 0x328
local PASSENGER_OBJECT_OFFSET = 0x32C

-- Occupant object to native zero-based PlayerId.
local OBJECT_PLAYER_ID_OFFSET = 0xC0

-- Track-marker configuration.
local MARKER_TAG_CLASS = "eqip"
local MARKER_TAG_NAME = "powerups\\health pack"
local MARKER_RESPAWN_TIME = nil
local MARKER_DO_RESPAWN = false

local MARKER_STEM_SPACING = 0.25
local MARKER_STEM_LENGTH = 3
local MARKER_CROSSBAR_HALF_WIDTH = 0.25

local next_instance_id = 0


-- Build the point list for one origin's directional T marker.
local function build_direction_marker_points(
    origin_x,
    origin_y,
    origin_z,
    dest_x,
    dest_y,
    facing  -- Orients the T only; teleport does not set vehicle facing.
)
    local forward_x, forward_y

    if facing then
        forward_x, forward_y = math.cos(facing), math.sin(facing)
    else
        local dx = dest_x - origin_x
        local dy = dest_y - origin_y
        local length = math.sqrt(dx * dx + dy * dy)

        if length > 0.0001 then
            forward_x = dx / length
            forward_y = dy / length
        else
            forward_x, forward_y = 1, 0
        end
    end

    local right_x = -forward_y
    local right_y = forward_x

    local points = {
        {
            x = origin_x,
            y = origin_y,
            z = origin_z,
        },

        {
            x = origin_x + right_x * MARKER_CROSSBAR_HALF_WIDTH,
            y = origin_y + right_y * MARKER_CROSSBAR_HALF_WIDTH,
            z = origin_z,
        },

        {
            x = origin_x - right_x * MARKER_CROSSBAR_HALF_WIDTH,
            y = origin_y - right_y * MARKER_CROSSBAR_HALF_WIDTH,
            z = origin_z,
        },
    }

    for i = 1, MARKER_STEM_LENGTH do
        points[#points + 1] = {
            x = origin_x - forward_x * MARKER_STEM_SPACING * i,
            y = origin_y - forward_y * MARKER_STEM_SPACING * i,
            z = origin_z,
        }
    end

    return points
end


-- Return the object id of the vehicle this player is riding, or nil.
local function get_player_vehicle_id(player_id)
    local ok, player_object_id = pcall(getplayerobjectid, player_id)

    if not ok or not player_object_id then
        return nil
    end

    local player_object = getobject(player_object_id)

    if not player_object then
        return nil
    end

    local vehicle_id = readdword(player_object + VEHICLE_ID_OFFSET)

    if vehicle_id == NONE_ID then
        return nil
    end

    return vehicle_id
end


-- Convert an occupant object id to the native Phasor PlayerId.
--
-- object +0xC0 is already the zero-based PlayerId in this
-- environment. Do not pass this through resolveplayer().
local function object_id_to_player(object_id)
    if not object_id or object_id == NONE_ID then
        return nil
    end

    local object = getobject(object_id)

    if not object then
        return nil
    end

    return readword(object + OBJECT_PLAYER_ID_OFFSET)
end


-- Return the PlayerId occupying a specific seat of a vehicle.
--
-- Seat:
--   0 = driver
--   1 = passenger
--   2 = gunner
local function get_vehicle_seat_player(vehicle_object, seat)
    if not vehicle_object then
        return nil
    end

    local occupant_offset

    if seat == 0 then
        occupant_offset = DRIVER_OBJECT_OFFSET
    elseif seat == 1 then
        occupant_offset = PASSENGER_OBJECT_OFFSET
    elseif seat == 2 then
        occupant_offset = GUNNER_OBJECT_OFFSET
    else
        return nil
    end

    local occupant_object_id =
        readdword(vehicle_object + occupant_offset)

    if not occupant_object_id or occupant_object_id == NONE_ID then
        return nil
    end

    return object_id_to_player(occupant_object_id)
end


-- Return whether a point is inside a sphere.
local function in_sphere(px, py, pz, ox, oy, oz, radius)
    local dx = ox - px
    local dy = oy - py
    local dz = oz - pz

    return (dx * dx + dy * dy + dz * dz) <= radius * radius
end


-- Create a vehicle-portals instance.
function VehiclePortals.new(config)
    assert(
        config and config.portals and #config.portals > 0,
        "VehiclePortals.new requires a non-empty config.portals list"
    )

    local required_numbers = {
        "origin_x", "origin_y", "origin_z", "radius",
        "dest_x", "dest_y", "dest_z",
    }
    for i, portal in ipairs(config.portals) do
        for _, key in ipairs(required_numbers) do
            assert(type(portal[key]) == "number",
                string.format("VehiclePortals.new: portals[%d].%s must be a number", i, key))
        end
        if portal.facing ~= nil then
            assert(type(portal.facing) == "number",
                string.format("VehiclePortals.new: portals[%d].facing must be a number when set", i))
        end
    end

    next_instance_id = next_instance_id + 1

    local self = setmetatable({}, VehiclePortals)

    self.portals = config.portals

    self.update_delay_ms =
        config.update_delay_ms or DEFAULT_UPDATE_DELAY_MS

    if config.teleport_cooldown_seconds ~= nil then
        self.teleport_cooldown_seconds = config.teleport_cooldown_seconds
    else
        self.teleport_cooldown_seconds = DEFAULT_TELEPORT_COOLDOWN_SECONDS
    end

    if config.markers ~= nil then
        self.markers = config.markers and true or false
    else
        self.markers = true
    end

    self.debug_marker_poll_interval_ms =
        config.debug_marker_poll_interval_ms
        or DEFAULT_DEBUG_MARKER_POLL_INTERVAL_MS

    self.debug_marker_max_retry_interval_ms =
        config.debug_marker_max_retry_interval_ms
        or DEFAULT_DEBUG_MARKER_MAX_RETRY_INTERVAL_MS

    self.debug_marker_drift_tolerance =
        config.debug_marker_drift_tolerance
        or DEFAULT_DEBUG_MARKER_DRIFT_TOLERANCE

    self.debug_log =
        config.debug_log or false

    -- tag id -> required trigger seat.
    self.vehicle_seats_by_tag = {}

    -- vehicle id -> os.time() before which it cannot teleport again.
    self.vehicle_cooldown_until = {}

    self.marker_tag_id = nil
    self.debug_marker_data = {}
    -- object id -> true for every currently-live track marker.
    -- Kept as a flat set for on_object_interaction, which can fire
    -- for any object on the map, not just these markers.
    self.marker_ids = {}
    self._debug_marker_poll_started = false

    self._deferred_update_fn =
        string.format(
            "__VehiclePortals_%d_DeferredUpdate",
            next_instance_id
        )

    _G[self._deferred_update_fn] =
        function()
            return self:_deferred_rebuild()
        end

    self._debug_marker_poll_fn =
        string.format(
            "__VehiclePortals_%d_DebugMarkerPoll",
            next_instance_id
        )

    _G[self._debug_marker_poll_fn] =
        function()
            return self:_respawn_missing_markers()
        end

    return self
end


-- Resolve configured vehicle tags for the current round.
function VehiclePortals:_rebuild_vehicle_seats()
    self.vehicle_seats_by_tag = {}

    for _, entry in ipairs(VEHICLE_SEATS) do
        local tag_id = gettagid("vehi", entry.tag_name)

        if tag_id and tag_id ~= 0 then
            self.vehicle_seats_by_tag[tag_id] = entry.seat
        else
            hprintf(string.format(
                "[vehicle-portals] WARNING: could not resolve tag \"%s\", skipped.",
                entry.tag_name
            ))
        end
    end
end


-- Spawn one track marker.
function VehiclePortals:_spawn_one_marker(x, y, z)
    local ok, id = pcall(
        createobject,
        self.marker_tag_id,
        0,
        MARKER_RESPAWN_TIME,
        MARKER_DO_RESPAWN,
        x,
        y,
        z
    )

    if ok and id then
        self.marker_ids[id] = true
        return id
    end
end


-- Spawn and track one track marker.
function VehiclePortals:_spawn_tracked_marker(x, y, z)
    local id = self:_spawn_one_marker(x, y, z)

    if not id then
        return nil
    end

    return {
        id = id,
        x = x,
        y = y,
        z = z,
        fail_count = 0,
        attempt_count = 0,
        next_retry_tick = 0,
    }
end


-- Spawn track markers for all configured portals.
function VehiclePortals:_spawn_markers()
    if not self.markers then
        return
    end

    -- Re-resolve each round. A map change can stale a cached tag id.
    self.marker_tag_id = nil
    local tag_id = gettagid(MARKER_TAG_CLASS, MARKER_TAG_NAME)
    if not tag_id or tag_id == 0 then
        hprintf(
            "[vehicle-portals] WARNING: could not resolve track marker tag, markers skipped this round."
        )
        return
    end
    self.marker_tag_id = tag_id

    for _, data in ipairs(self.debug_marker_data) do
        if data.id then
            self.marker_ids[data.id] = nil
        end
        pcall(destroyobject, data.id)
    end

    self.debug_marker_data = {}
    self.marker_ids = {}

    for _, portal in ipairs(self.portals) do
        local direction_points =
            build_direction_marker_points(
                portal.origin_x,
                portal.origin_y,
                portal.origin_z,
                portal.dest_x,
                portal.dest_y,
                portal.facing
            )

        for _, point in ipairs(direction_points) do
            local data =
                self:_spawn_tracked_marker(
                    point.x,
                    point.y,
                    point.z
                )

            if data then
                self.debug_marker_data[#self.debug_marker_data + 1] =
                    data
            end
        end

        local dest_data =
            self:_spawn_tracked_marker(
                portal.dest_x,
                portal.dest_y,
                portal.dest_z
            )

        if dest_data then
            self.debug_marker_data[#self.debug_marker_data + 1] =
                dest_data
        end
    end

    if not self._debug_marker_poll_started then
        self._debug_marker_poll_started = true

        registertimer(
            self.debug_marker_poll_interval_ms,
            self._debug_marker_poll_fn
        )
    end
end


-- Return the backoff delay in poll ticks after a failed respawn.
function VehiclePortals:_marker_retry_delay_ticks(fail_count)
    local max_ticks =
        math.max(
            1,
            math.ceil(
                self.debug_marker_max_retry_interval_ms
                / self.debug_marker_poll_interval_ms
            )
        )

    local ticks =
        math.floor(2 ^ math.min(fail_count, 16))

    return math.min(max_ticks, ticks)
end


-- Return whether a tracked marker is missing or has drifted.
function VehiclePortals:_marker_needs_respawn(data)
    if not getobject(data.id) then
        return true, "missing", false
    end

    local ok, cur_x, cur_y =
        pcall(getobjectcoords, data.id)

    if not ok or not cur_x then
        return false
    end

    local dx = cur_x - data.x
    local dy = cur_y - data.y

    local drift =
        math.sqrt(dx * dx + dy * dy)

    if drift > self.debug_marker_drift_tolerance then
        return true,
            string.format("drifted %.3f units", drift),
            true
    end

    return false
end


-- Respawn missing or drifted track markers.
function VehiclePortals:_respawn_missing_markers()
    local ok, err = pcall(function()
        self._debug_marker_poll_tick =
            (self._debug_marker_poll_tick or 0) + 1

        local tick = self._debug_marker_poll_tick

        for _, data in ipairs(self.debug_marker_data) do
            local needs_respawn, reason, still_alive =
                self:_marker_needs_respawn(data)

            if needs_respawn
                and tick >= data.next_retry_tick then

                local old_id = data.id

                data.attempt_count =
                    data.attempt_count + 1

                if still_alive then
                    pcall(destroyobject, old_id)
                end
                -- Always drop the old id from the deny set, even
                -- when create fails. Otherwise a recycled object
                -- id can wrongly block a real pickup.
                if old_id then
                    self.marker_ids[old_id] = nil
                end

                local new_id =
                    self:_spawn_one_marker(
                        data.x,
                        data.y,
                        data.z
                    )

                if new_id then
                    if self.debug_log then
                        hprintf(string.format(
                            "[vehicle-portals] Respawned debug marker (%s): old id 0x%X, new id 0x%X at (%.3f, %.3f, %.3f).",
                            reason,
                            old_id or 0,
                            new_id,
                            data.x,
                            data.y,
                            data.z
                        ))
                    end

                    data.id = new_id
                    data.fail_count = 0
                    data.attempt_count = 0
                    data.next_retry_tick = 0

                else
                    data.fail_count =
                        data.fail_count + 1

                    local delay_ticks =
                        self:_marker_retry_delay_ticks(
                            data.fail_count
                        )

                    data.next_retry_tick =
                        tick + delay_ticks

                    if self.debug_log then
                        hprintf(string.format(
                            "[vehicle-portals] Failed to respawn debug marker (%s): old id 0x%X at (%.3f, %.3f, %.3f) -- consecutive failures %d, next retry in ~%d ms.",
                            reason,
                            old_id or 0,
                            data.x,
                            data.y,
                            data.z,
                            data.fail_count,
                            delay_ticks
                                * self.debug_marker_poll_interval_ms
                        ))
                    end
                end
            end
        end
    end)

    if not ok and self.debug_log then
        hprintf(
            "[vehicle-portals] _respawn_missing_markers error (recovered): "
                .. tostring(err)
        )
    end

    return true
end


-- Rebuild vehicle tags and spawn markers after the deferred delay.
function VehiclePortals:_deferred_rebuild()
    self:_rebuild_vehicle_seats()
    self:_spawn_markers()

    return false
end


-- Called from the consuming script's OnNewGame.
--
-- Clears per-round cooldown and tag cache, then deferred-rebuilds
-- seats and track markers.
function VehiclePortals:on_new_game(map)
    self.vehicle_cooldown_until = {}
    self.marker_tag_id = nil
    registertimer(
        self.update_delay_ms,
        self._deferred_update_fn
    )
end


local DEBUG_LOG_THROTTLE_TICKS = 30


-- Called from the consuming script's OnClientUpdate.
function VehiclePortals:on_client_update(player)
    local vehicle_id =
        get_player_vehicle_id(player)

    if not vehicle_id then
        return
    end

    local vehicle_object =
        getobject(vehicle_id)

    if not vehicle_object then
        return
    end

    self._debug_tick =
        (self._debug_tick or 0) + 1

    local should_log =
        self.debug_log
        and (self._debug_tick % DEBUG_LOG_THROTTLE_TICKS == 0)

    local vehicle_tag =
        readdword(
            vehicle_object + VEHICLE_TAG_OFFSET
        )

    local required_seat =
        self.vehicle_seats_by_tag[vehicle_tag]

    if should_log then
        hprintf(string.format(
            "[vehicle-portals] DEBUG player %d: vehicle_id=0x%X vehicle_tag=0x%X required_seat=%s",
            player,
            vehicle_id,
            vehicle_tag,
            tostring(required_seat)
        ))
    end

    if required_seat == nil then
        return
    end


    -- Whether this player occupies the configured seat.
    -- Read from the vehicle rather than stored against the player.

    local occupant_player =
        get_vehicle_seat_player(
            vehicle_object,
            required_seat
        )

    if should_log then
        hprintf(string.format(
            "[vehicle-portals] DEBUG player %d: required_seat=%d occupant_player=%s",
            player,
            required_seat,
            tostring(occupant_player)
        ))
    end

    if occupant_player ~= player then
        return
    end


    -- Vehicle cooldown, keyed by vehicle id.

    local cooldown_until =
        self.vehicle_cooldown_until[vehicle_id]

    if cooldown_until
        and os.time() < cooldown_until then

        return
    end


    -- Vehicle position, same source as vehicle-flingers.lua.

    local ok, vx, vy, vz = pcall(getobjectcoords, vehicle_id)
    if not ok or not vx then
        return
    end


    -- Portal detection.

    for i, portal in ipairs(self.portals) do
        local in_range =
            in_sphere(
                vx,
                vy,
                vz,
                portal.origin_x,
                portal.origin_y,
                portal.origin_z,
                portal.radius
            )

        if should_log then
            local dx =
                portal.origin_x - vx

            local dy =
                portal.origin_y - vy

            local dz =
                portal.origin_z - vz

            hprintf(string.format(
                "[vehicle-portals] DEBUG player %d: pos=(%.3f, %.3f, %.3f) portal#%d dist=%.3f radius=%.3f in_range=%s",
                player,
                vx,
                vy,
                vz,
                i,
                math.sqrt(
                    dx * dx
                    + dy * dy
                    + dz * dz
                ),
                portal.radius,
                tostring(in_range)
            ))
        end

        if in_range then
            local moved = pcall(
                movobjectcoords,
                vehicle_id,
                portal.dest_x,
                portal.dest_y,
                portal.dest_z
            )

            if moved and self.teleport_cooldown_seconds > 0 then
                self.vehicle_cooldown_until[vehicle_id] =
                    os.time() + self.teleport_cooldown_seconds
            elseif moved then
                self.vehicle_cooldown_until[vehicle_id] = nil
            end

            if moved and self.debug_log then
                hprintf(string.format(
                    "[vehicle-portals] player %d: vehicle 0x%X teleported to (%.3f, %.3f, %.3f).",
                    player,
                    vehicle_id,
                    portal.dest_x,
                    portal.dest_y,
                    portal.dest_z
                ))
            end

            break
        end
    end
end


-- Called from the consuming script's OnPlayerLeave.
function VehiclePortals:on_player_leave(player)
    -- No seat state to clean up.
    --
    -- Cooldowns remain keyed by vehicle id, so there is nothing
    -- player-specific to remove here.
end


-- Called from the consuming script's OnObjectInteraction.
--
-- Blocks pickup of this module's track-marker health packs. Returns
-- nil for everything else so other handlers can still run. A no-op
-- when markers is off or none are tracked, so it is safe to always
-- wire.
function VehiclePortals:on_object_interaction(player, objid, mapid)
    if objid and self.marker_ids[objid] then
        return false
    end
end


return VehiclePortals
