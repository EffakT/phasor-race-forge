--[[
    vehicle-flingers.lua - reusable Phasor vehicle flinger module

    Overwrites an occupied vehicle's linear velocity when that vehicle
    enters a trigger sphere. The boost vector replaces whatever
    momentum the vehicle already had, including horizontal speed. A
    launch meant to go straight up, such as {0, 0, 1.5}, will also
    zero existing X/Y motion.

    A flinger may also teleport the vehicle first, then apply the
    launch in the same OnClientUpdate pass, and it may write angular
    velocity (spin) on each axis.

    Unlike vehicle-portals.lua, there is no vehicle-type or seat
    restriction. Any occupied vehicle that enters the sphere is
    flung. Empty vehicles are never detected: the module only finds
    vehicles by walking each connected player's current vehicle from
    OnClientUpdate.

    This is a MODULE, not a standalone Phasor script. It does not
    define GetRequiredVersion() or OnScriptLoad(), so Phasor will not
    load it directly.

    HOW TO IMPORT
    =============

        local VehicleFlingers = dofile(
            getprofilepath() .. "scripts\\modules\\vehicle-flingers.lua"
        )

        local vehicle_flingers = VehicleFlingers.new({
            flingers = {
                {origin_x = -47.22, origin_y = -77.13, origin_z = 65.67,
                 radius = 2.5,
                 teleport_x = -47.22, teleport_y = -77.13, teleport_z = 90.00,
                 boost_x = 0.82, boost_y = 0.82, boost_z = 0.035,
                 spin_roll = 0.15},
            },
        })

        function GetRequiredVersion() return 200 end
        function OnNewGame(map)
            vehicle_flingers:on_new_game(map)
        end
        function OnClientUpdate(player)
            vehicle_flingers:on_client_update(player)
        end
        function OnObjectInteraction(player, objid, mapid)
            return vehicle_flingers:on_object_interaction(player, objid, mapid)
        end

    OnNewGame and OnClientUpdate are required. OnNewGame resolves the
    marker tag and spawns this round's bullseyes when markers is on.
    OnClientUpdate is the entire detection path. OnObjectInteraction
    denies pickup of the ring and center markers and is a no-op when
    markers is off.

    See ba-track-1.lua for the complete BoardingAction example.


    CONFIGURATION
    =============

    Required:

      flingers
        Ordered list of flinger definitions. Each entry needs numeric
        origin_x, origin_y, origin_z, radius, boost_x, boost_y, and
        boost_z.

        A vehicle occupied by a connected player, within radius of
        the origin, has its velocity set to the boost vector. Entries
        are checked in list order. Only the first match per tick
        fires.

        teleport_x, teleport_y, and teleport_z are optional and must
        be set as a group or omitted entirely. When present, the
        vehicle is moved there with movobjectcoords() before the
        velocity overwrite, in the same tick.

        spin_pitch, spin_yaw, and spin_roll are optional and
        independent. An omitted or 0 value writes 0 on that axis,
        which clears existing spin. That matches the linear boost
        overwrite.

    Optional:

      fling_cooldown_seconds = 2
        Per-vehicle cooldown after a successful fling, keyed by
        vehicle_id. It applies to every flinger, not only the one
        that just fired. Explicit nil uses the default. 0 disables
        the cooldown.

        OnClientUpdate runs every tick. Without a cooldown, a
        vehicle that stays inside the sphere would have its velocity
        pinned to the boost vector every tick and could hover instead
        of launching once.

      update_delay_ms = 250
        Delay after OnNewGame before marker tag resolve and spawn.
        Only used when markers is on.

      markers = true
        Draw a flat bullseye for each trigger sphere: an outer health-
        pack ring at radius, an inner ring at half radius, and an
        overshield at the center. Pickup is blocked through
        on_object_interaction. Set false to skip the rings.

      debug_marker_poll_interval_ms = 2000
      debug_marker_max_retry_interval_ms = 60000
      debug_marker_drift_tolerance = 1.0
        Marker respawn tuning. Same meaning as vehicle-portals.lua.
        Only used when markers is on.

      debug_log = false
        Logs each fling, plus throttled position and distance
        diagnostics while a player is in a vehicle.


    VELOCITY
    ========

    Linear velocity lives at object +0x68 / +0x6C / +0x70 (x / y / z)
    on the generic object header. Those offsets have been live-tested
    on this server layout. Writes use getobject() plus the offset,
    the same address convention as vehicle-portals.lua.

    Applying a fling replaces existing momentum. It does not add to
    it.


    TELEPORT-THEN-LAUNCH
    ====================

    When teleport_x / teleport_y / teleport_z are set, the occupied
    vehicle is moved there before its velocity is overwritten. Both
    steps run in the same on_client_update pass that detected the
    sphere. In-game this reads as one action: drive into the trigger,
    appear already at the destination, already moving.

    This is a straight movobjectcoords() teleport. Retaining
    pre-teleport momentum would be discarded by the velocity write
    that follows.

    There is no separate teleport cooldown. fling_cooldown_seconds
    covers the combined action.


    ANGULAR VELOCITY
    ================

    Spin is written to object +0x8C / +0x90 / +0x94 (pitch / yaw /
    roll). Those offsets have been live-tested on vehicles, including
    spin_roll on the ba-track-1.lua launch pads.

    The same overwrite rule as linear velocity applies: omitted or 0
    on a spin axis writes 0 and stops existing rotation on that axis.


    MARKERS
    =======

    A trigger sphere has no in-world visual, so each flinger draws a
    flat bullseye in the horizontal XY plane. The outer ring sits at
    the configured radius. The inner ring is a visual halfway mark
    and is not used by in_sphere(). Point count scales with each
    ring's circumference so a small pad does not stack markers and a
    large one does not look like a polygon.

    The rings use the same health-pack tag as race-checkpoints.lua
    and vehicle-portals.lua. The center uses the overshield tag,
    which has been live-tested on ba-track-1.lua. If the overshield
    tag is missing, a warning is logged once and the rings still
    draw. If the health-pack tag fails, markers are skipped for the
    round.

    Halo's shared object table is fixed at 2048 slots. A large-radius
    flinger can spawn many markers. Set markers = false, or lower
    MARKER_RING_MAX_POINTS / raise MARKER_RING_POINT_SPACING, if a
    track with many large flingers approaches the cap. Type `objects`
    in the server console to read the live count.

    Pickup is blocked through on_object_interaction. The respawn poll
    still covers drift, unexpected destruction, and the case where
    OnObjectInteraction was not wired.
]]

local VehicleFlingers = {}
VehicleFlingers.__index = VehicleFlingers

local DEFAULT_UPDATE_DELAY_MS = 250
local DEFAULT_FLING_COOLDOWN_SECONDS = 2
local NONE_ID = 0xFFFFFFFF

-- Marker respawn defaults. Same meaning as vehicle-portals.lua.
local DEFAULT_DEBUG_MARKER_POLL_INTERVAL_MS = 2000
local DEFAULT_DEBUG_MARKER_MAX_RETRY_INTERVAL_MS = 60000
local DEFAULT_DEBUG_MARKER_DRIFT_TOLERANCE = 1.0

-- Live-tested generic object-header offsets.
local VEHICLE_ID_OFFSET = 0x11C -- on a biped: current vehicle object id
local VELOCITY_OFFSET = 0x68    -- on any object (generic header): x/y/z velocity

-- Live-tested vehicle angular-velocity offsets.
local ANGULAR_VELOCITY_OFFSET = 0x8C -- on any object (generic header): pitch/yaw/roll velocity

-- Ring tag matches race-checkpoints.lua and vehicle-portals.lua.
-- Center tag is optional and degrades gracefully if missing.
local MARKER_TAG_CLASS = "eqip"
local RING_MARKER_TAG_NAME = "powerups\\health pack"
local CENTER_MARKER_TAG_NAME = "powerups\\over shield"
local MARKER_RESPAWN_TIME = nil
local MARKER_DO_RESPAWN = false

-- Target spacing between adjacent ring points, and the clamp applied
-- to the resulting count.
local MARKER_RING_POINT_SPACING = 2.0
local MARKER_RING_MIN_POINTS = 6
local MARKER_RING_MAX_POINTS = 24

-- Inner ring radius as a fraction of the flinger's outer radius.
-- Visual only; in_sphere never checks it.
local MARKER_INNER_RING_RADIUS_FRACTION = 0.5

local next_instance_id = 0

-- Return how many points one ring of this radius should use.
local function ring_point_count(radius)
    local circumference = 2 * math.pi * radius
    local count = math.ceil(circumference / MARKER_RING_POINT_SPACING)
    return math.max(MARKER_RING_MIN_POINTS, math.min(MARKER_RING_MAX_POINTS, count))
end

-- Build one horizontal circle of points around the origin.
local function build_ring_points(origin_x, origin_y, origin_z, ring_radius)
    local count = ring_point_count(ring_radius)
    local points = {}
    for i = 0, count - 1 do
        local angle = i * (2 * math.pi / count)
        points[#points + 1] = {
            x = origin_x + ring_radius * math.cos(angle),
            y = origin_y + ring_radius * math.sin(angle),
            z = origin_z,
        }
    end
    return points
end

-- Build the outer and inner rings for one flinger's bullseye.
local function build_target_ring_points(origin_x, origin_y, origin_z, radius)
    local points = build_ring_points(origin_x, origin_y, origin_z, radius)
    local inner_points = build_ring_points(origin_x, origin_y, origin_z, radius * MARKER_INNER_RING_RADIUS_FRACTION)
    for _, point in ipairs(inner_points) do
        points[#points + 1] = point
    end
    return points
end

-- Return the object id of the vehicle this player is riding, or nil.
--
-- Duplicated from vehicle-portals.lua rather than shared so each
-- module stays self-contained.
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

-- Return whether a point is inside a sphere.
local function in_sphere(px, py, pz, ox, oy, oz, radius)
    local dx, dy, dz = ox - px, oy - py, oz - pz
    return (dx * dx + dy * dy + dz * dz) <= radius * radius
end

-- Create a vehicle-flingers instance.
function VehicleFlingers.new(config)
    assert(config and config.flingers and #config.flingers > 0,
        "VehicleFlingers.new requires a non-empty config.flingers list")

    local required_numbers = {
        "origin_x", "origin_y", "origin_z", "radius",
        "boost_x", "boost_y", "boost_z",
    }

    -- Teleport fields are all three or none. Origin, radius, and
    -- boost must be numbers.
    for i, fling in ipairs(config.flingers) do
        for _, key in ipairs(required_numbers) do
            assert(type(fling[key]) == "number",
                string.format("VehicleFlingers.new: flingers[%d].%s must be a number", i, key))
        end
        local teleport_field_count =
            (fling.teleport_x ~= nil and 1 or 0) +
            (fling.teleport_y ~= nil and 1 or 0) +
            (fling.teleport_z ~= nil and 1 or 0)
        assert(teleport_field_count == 0 or teleport_field_count == 3,
            string.format("VehicleFlingers.new: flingers[%d] must set all of teleport_x/teleport_y/teleport_z or none", i))
        if teleport_field_count == 3 then
            assert(type(fling.teleport_x) == "number" and type(fling.teleport_y) == "number" and type(fling.teleport_z) == "number",
                string.format("VehicleFlingers.new: flingers[%d] teleport_x/y/z must be numbers", i))
        end
        for _, key in ipairs({"spin_pitch", "spin_yaw", "spin_roll"}) do
            if fling[key] ~= nil then
                assert(type(fling[key]) == "number",
                    string.format("VehicleFlingers.new: flingers[%d].%s must be a number when set", i, key))
            end
        end
    end

    next_instance_id = next_instance_id + 1
    local self = setmetatable({}, VehicleFlingers)

    self.flingers = config.flingers
    self.update_delay_ms = config.update_delay_ms or DEFAULT_UPDATE_DELAY_MS
    if config.fling_cooldown_seconds ~= nil then
        self.fling_cooldown_seconds = config.fling_cooldown_seconds
    else
        self.fling_cooldown_seconds = DEFAULT_FLING_COOLDOWN_SECONDS
    end
    if config.markers ~= nil then
        self.markers = config.markers and true or false
    else
        self.markers = true
    end
    self.debug_marker_poll_interval_ms =
        config.debug_marker_poll_interval_ms or DEFAULT_DEBUG_MARKER_POLL_INTERVAL_MS
    self.debug_marker_max_retry_interval_ms =
        config.debug_marker_max_retry_interval_ms or DEFAULT_DEBUG_MARKER_MAX_RETRY_INTERVAL_MS
    self.debug_marker_drift_tolerance =
        config.debug_marker_drift_tolerance or DEFAULT_DEBUG_MARKER_DRIFT_TOLERANCE
    self.debug_log = config.debug_log or false

    -- vehicle id -> os.time() before which it will not fling again.
    self.vehicle_cooldown_until = {}

    -- ring_marker_tag_id and center_marker_tag_id are resolved once
    -- and reused. center_marker_tag_id can stay nil if that tag
    -- fails, tracked by _center_marker_tag_failed so the warning
    -- logs only once. debug_marker_data is rebuilt each round.
    self.ring_marker_tag_id = nil
    self.center_marker_tag_id = nil
    self._center_marker_tag_failed = false
    self.debug_marker_data = {}
    -- object id -> true for every currently-live marker.
    -- Kept as a flat set for on_object_interaction, which can fire
    -- for any object on the map, not just these markers.
    self.marker_ids = {}
    self._debug_marker_poll_started = false

    self._deferred_update_fn = string.format("__VehicleFlingers_%d_DeferredUpdate", next_instance_id)
    _G[self._deferred_update_fn] = function() return self:_deferred_rebuild() end

    self._debug_marker_poll_fn = string.format("__VehicleFlingers_%d_DebugMarkerPoll", next_instance_id)
    _G[self._debug_marker_poll_fn] = function() return self:_respawn_missing_markers() end

    return self
end

-- Spawn one marker and return its object id.
function VehicleFlingers:_spawn_one_marker(tag_id, x, y, z)
    local ok, id = pcall(
        createobject, tag_id, 0, MARKER_RESPAWN_TIME, MARKER_DO_RESPAWN,
        x, y, z
    )
    if ok and id then
        self.marker_ids[id] = true
        return id
    end
end

-- Spawn one marker and wrap it in a tracked respawn entry.
--
-- tag_id is kept on the entry so respawn can recreate a center
-- marker with its own tag, not the ring's.
function VehicleFlingers:_spawn_tracked_marker(tag_id, x, y, z)
    local id = self:_spawn_one_marker(tag_id, x, y, z)
    if not id then
        return nil
    end
    return {id = id, tag_id = tag_id, x = x, y = y, z = z, fail_count = 0, attempt_count = 0, next_retry_tick = 0}
end

-- Spawn this round's bullseye markers.
--
-- Destroys every previously tracked marker before creating this
-- round's set. Also starts the respawn poll timer once; it reads
-- self.debug_marker_data fresh each tick.
function VehicleFlingers:_spawn_markers()
    if not self.markers then
        return
    end

    -- The ring tag is required. A ring-less display is not worth
    -- showing, so abort the whole feature if this fails.
    if not self.ring_marker_tag_id then
        local tag_id = gettagid(MARKER_TAG_CLASS, RING_MARKER_TAG_NAME)
        if not tag_id or tag_id == 0 then
            hprintf("[vehicle-flingers] WARNING: could not resolve ring marker tag, debug markers skipped this round.")
            return
        end
        self.ring_marker_tag_id = tag_id
    end

    -- The center tag is optional. Failure degrades gracefully: warn
    -- once, keep drawing rings without a center marker.
    if not self.center_marker_tag_id and not self._center_marker_tag_failed then
        local tag_id = gettagid(MARKER_TAG_CLASS, CENTER_MARKER_TAG_NAME)
        if tag_id and tag_id ~= 0 then
            self.center_marker_tag_id = tag_id
        else
            self._center_marker_tag_failed = true
            hprintf(string.format(
                "[vehicle-flingers] WARNING: could not resolve center marker tag (\"%s\"), center marker skipped -- ring still shown.",
                CENTER_MARKER_TAG_NAME
            ))
        end
    end

    for _, data in ipairs(self.debug_marker_data) do
        if data.id then
            self.marker_ids[data.id] = nil
        end
        pcall(destroyobject, data.id)
    end
    self.debug_marker_data = {}
    self.marker_ids = {}

    for _, fling in ipairs(self.flingers) do
        local ring_points = build_target_ring_points(fling.origin_x, fling.origin_y, fling.origin_z, fling.radius)
        for _, point in ipairs(ring_points) do
            local data = self:_spawn_tracked_marker(self.ring_marker_tag_id, point.x, point.y, point.z)
            if data then
                self.debug_marker_data[#self.debug_marker_data + 1] = data
            end
        end

        if self.center_marker_tag_id then
            local center_data = self:_spawn_tracked_marker(
                self.center_marker_tag_id, fling.origin_x, fling.origin_y, fling.origin_z
            )
            if center_data then
                self.debug_marker_data[#self.debug_marker_data + 1] = center_data
            end
        end
    end

    if not self._debug_marker_poll_started then
        self._debug_marker_poll_started = true
        registertimer(self.debug_marker_poll_interval_ms, self._debug_marker_poll_fn)
    end
end

-- Return the backoff delay in poll ticks after a failed respawn.
function VehicleFlingers:_marker_retry_delay_ticks(fail_count)
    local max_ticks = math.max(1, math.ceil(self.debug_marker_max_retry_interval_ms / self.debug_marker_poll_interval_ms))
    local ticks = math.floor(2 ^ math.min(fail_count, 16))
    return math.min(max_ticks, ticks)
end

-- Return whether a tracked marker is missing or has drifted.
function VehicleFlingers:_marker_needs_respawn(data)
    if not getobject(data.id) then
        return true, "missing", false
    end

    local ok, cur_x, cur_y = pcall(getobjectcoords, data.id)
    if not ok or not cur_x then
        return false
    end

    local dx, dy = cur_x - data.x, cur_y - data.y
    local drift = math.sqrt(dx * dx + dy * dy)
    if drift > self.debug_marker_drift_tolerance then
        return true, string.format("drifted %.3f units", drift), true
    end

    return false
end

-- Respawn missing or drifted track markers.
function VehicleFlingers:_respawn_missing_markers()
    local ok, err = pcall(function()
        self._debug_marker_poll_tick = (self._debug_marker_poll_tick or 0) + 1
        local tick = self._debug_marker_poll_tick

        for _, data in ipairs(self.debug_marker_data) do
            local needs_respawn, reason, still_alive = self:_marker_needs_respawn(data)

            if needs_respawn and tick >= data.next_retry_tick then
                local old_id = data.id
                data.attempt_count = data.attempt_count + 1

                -- A missing marker is already gone. A drifted one is
                -- still a live object; leaving it while creating a
                -- replacement would double the marker.
                if still_alive then
                    pcall(destroyobject, old_id)
                end
                -- Always drop the old id from the deny set, even
                -- when create fails. Otherwise a recycled object
                -- id can wrongly block a real pickup.
                if old_id then
                    self.marker_ids[old_id] = nil
                end

                local new_id = self:_spawn_one_marker(data.tag_id, data.x, data.y, data.z)

                if new_id then
                    if self.debug_log then
                        hprintf(string.format(
                            "[vehicle-flingers] Respawned debug marker (%s): old id 0x%X, new id 0x%X at (%.3f, %.3f, %.3f).",
                            reason, old_id or 0, new_id, data.x, data.y, data.z
                        ))
                    end
                    data.id = new_id
                    data.fail_count = 0
                    data.attempt_count = 0
                    data.next_retry_tick = 0
                else
                    data.fail_count = data.fail_count + 1
                    local delay_ticks = self:_marker_retry_delay_ticks(data.fail_count)
                    data.next_retry_tick = tick + delay_ticks
                    if self.debug_log then
                        hprintf(string.format(
                            "[vehicle-flingers] Failed to respawn debug marker (%s): old id 0x%X at (%.3f, %.3f, %.3f) -- consecutive failures %d, next retry in ~%d ms.",
                            reason, old_id or 0, data.x, data.y, data.z, data.fail_count, delay_ticks * self.debug_marker_poll_interval_ms
                        ))
                    end
                end
            end
        end
    end)

    if not ok and self.debug_log then
        hprintf("[vehicle-flingers] _respawn_missing_markers error (recovered): " .. tostring(err))
    end

    return true
end

-- Spawn markers once the round's tag table has settled.
function VehicleFlingers:_deferred_rebuild()
    self:_spawn_markers()
    return false
end

-- Called from the consuming script's OnNewGame.
--
-- No-op unless markers is enabled.
function VehicleFlingers:on_new_game(map)
    if self.markers then
        registertimer(self.update_delay_ms, self._deferred_update_fn)
    end
end

-- How often on_client_update logs diagnostic lines while debug_log
-- is on and a player is in a vehicle.
local DEBUG_LOG_THROTTLE_TICKS = 30

-- Called from the consuming script's OnClientUpdate.
--
-- If the player is in a vehicle inside a configured radius, optionally
-- teleport it, then overwrite its linear and angular velocity. Only
-- occupied vehicles are detected.
function VehicleFlingers:on_client_update(player)
    local vehicle_id = get_player_vehicle_id(player)
    if not vehicle_id then
        return
    end

    local vehicle_object = getobject(vehicle_id)
    if not vehicle_object then
        return
    end

    local cooldown_until = self.vehicle_cooldown_until[vehicle_id]
    if cooldown_until and os.time() < cooldown_until then
        return
    end

    local ok, vx, vy, vz = pcall(getobjectcoords, vehicle_id)
    if not ok or not vx then
        return
    end

    -- Throttled regardless of where this call returns below.
    self._debug_tick = (self._debug_tick or 0) + 1
    local should_log = self.debug_log and (self._debug_tick % DEBUG_LOG_THROTTLE_TICKS == 0)

    for i, fling in ipairs(self.flingers) do
        local in_range = in_sphere(vx, vy, vz, fling.origin_x, fling.origin_y, fling.origin_z, fling.radius)

        if should_log then
            local dx = fling.origin_x - vx
            local dy = fling.origin_y - vy
            local dz = fling.origin_z - vz
            hprintf(string.format(
                "[vehicle-flingers] DEBUG player %d: vehicle_id=0x%X pos=(%.3f, %.3f, %.3f) flinger#%d dist=%.3f radius=%.3f in_range=%s",
                player, vehicle_id, vx, vy, vz, i, math.sqrt(dx * dx + dy * dy + dz * dz), fling.radius, tostring(in_range)
            ))
        end

        if in_range then
            -- Move first so the velocity overwrite lands on the
            -- vehicle at its new position. pcall-guarded: the object
            -- id can go stale between getobject and the writes.
            local write_ok = pcall(function()
                if fling.teleport_x then
                    movobjectcoords(vehicle_id, fling.teleport_x, fling.teleport_y, fling.teleport_z)
                end

                writefloat(vehicle_object + VELOCITY_OFFSET, fling.boost_x)
                writefloat(vehicle_object + VELOCITY_OFFSET + 0x4, fling.boost_y)
                writefloat(vehicle_object + VELOCITY_OFFSET + 0x8, fling.boost_z)

                -- Omitted or 0 spin_* writes 0 (intentional overwrite).
                writefloat(vehicle_object + ANGULAR_VELOCITY_OFFSET, fling.spin_pitch or 0)
                writefloat(vehicle_object + ANGULAR_VELOCITY_OFFSET + 0x4, fling.spin_yaw or 0)
                writefloat(vehicle_object + ANGULAR_VELOCITY_OFFSET + 0x8, fling.spin_roll or 0)
            end)

            if write_ok and self.fling_cooldown_seconds > 0 then
                self.vehicle_cooldown_until[vehicle_id] = os.time() + self.fling_cooldown_seconds
            elseif write_ok then
                -- Cooldown 0: do not arm a block.
                self.vehicle_cooldown_until[vehicle_id] = nil
            end
            if write_ok and self.debug_log then
                hprintf(string.format(
                    "[vehicle-flingers] player %d: vehicle 0x%X %sflung with boost (%.3f, %.3f, %.3f), spin (%.3f, %.3f, %.3f).",
                    player, vehicle_id,
                    fling.teleport_x and string.format("teleported to (%.3f, %.3f, %.3f) and ", fling.teleport_x, fling.teleport_y, fling.teleport_z) or "",
                    fling.boost_x, fling.boost_y, fling.boost_z,
                    fling.spin_pitch or 0, fling.spin_yaw or 0, fling.spin_roll or 0
                ))
            end
            break
        end
    end
end

-- Called from the consuming script's OnObjectInteraction.
--
-- Blocks pickup of this module's ring and center markers. Returns
-- nil for everything else so other handlers can still run. A no-op
-- when markers is off or none are tracked, so it is safe to always
-- wire.
function VehicleFlingers:on_object_interaction(player, objid, mapid)
    if objid and self.marker_ids[objid] then
        return false
    end
end

return VehicleFlingers
