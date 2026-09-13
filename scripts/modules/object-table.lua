--[[
    object-table.lua - reusable Phasor object-table occupancy monitor

    Halo has one fixed-size table for every live world object: bipeds,
    vehicles, weapons, equipment, projectiles, scenery, and corpses.

    When that table fills, createobject fails and clients stop spawning
    because there is no slot left for a new biped. This module does not
    free slots. It only reports when occupancy is close to the cap.

    This is a MODULE, not a standalone Phasor script. It does not
    define GetRequiredVersion() or OnScriptLoad(), so Phasor will not
    load it directly.

    HOW TO IMPORT
    =============

    See race-checkpoints.lua for why dofile() and getprofilepath() are
    used to load modules:

        local ObjectTable = dofile(
            getprofilepath() .. "scripts\\modules\\object-table.lua"
        )

        local object_table = ObjectTable.new({})

        function GetRequiredVersion() return 200 end
        function OnScriptLoad(processId, game, persistent)
            object_table:on_script_load()
        end
        function OnScriptUnload()
            object_table:on_script_unload()
        end
        function OnNewGame(map)
            object_table:on_new_game(map)
        end
        function OnGameEnd(stage)
            object_table:on_game_end(stage)
        end
        function OnServerCommand(player, command)
            return object_table:on_server_command(player, command)
        end

    CONFIGURATION
    =============

    Optional:

      warn_at = 1800
        Log a warning when the in-use count reaches this value. 2048 is
        the hard cap, but a joining player also needs a biped and
        starting weapons, so the warning is raised before the table is
        actually full.

      poll_interval_ms = 2000
        How often occupancy is checked.

      command = "objects"
        Server-console / rcon command that prints the live count.
        Always available while this module is loaded.

      object_header_pointer = 0x744C18
        Static pointer used by the retail PC dedicated server
        (haloded.exe). Community CE offset lists often use 0x6C69F0
        instead; that address is not valid here.


    OBJECT TABLE LAYOUT
    ===================

    readdword(0x744C18) returns the object data-array header. The same
    header fields documented for CE still apply:

      +0x20  word  maximum slot count (2048)
      +0x30  word  current in-use count

    If the maximum is not 2048, the pointer is wrong or a map is not
    loaded yet. The monitor keeps retrying and logs that failure once.
]]

local ObjectTable = {}

ObjectTable.__index = ObjectTable

-- Retail PC (haloded.exe) static pointer to the object data-array header.
-- CE builds use a different address and must not reuse this default.

local DEFAULT_OBJECT_HEADER_POINTER = 0x744C18
local HEADER_MAX_OFFSET = 0x20
local HEADER_CURRENT_OFFSET = 0x30
local EXPECTED_MAX = 2048

local DEFAULT_WARN_AT = 1800
local DEFAULT_POLL_INTERVAL_MS = 2000
local DEFAULT_COMMAND = "objects"

-- Re-log while still over the threshold only if occupancy climbed this
-- much since the last line, so a stuck-near-limit round does not flood.

local RELLOG_STEP = 50

local next_instance_id = 0

-- Trim leading and trailing whitespace.

local function trim(s)
    return s:match("^%s*(.-)%s*$")
end

-- Print to the server console, and to the issuing player when the
-- command came from rcon rather than the dedicated-server console.

local function reply(player, text)
    hprintf(text)

    if player then
        pcall(privatesay, player, text)
    end
end

-- Read live occupancy from the object header.
-- Returns current, max, or nil plus a short failure reason.

local function read_occupancy(pointer)
    local ok_ptr, header = pcall(readdword, pointer)

    if not ok_ptr or type(header) ~= "number" or header == 0 then
        return nil, nil, "pointer"
    end

    local ok_max, max = pcall(readword, header + HEADER_MAX_OFFSET)
    local ok_cur, current = pcall(readword, header + HEADER_CURRENT_OFFSET)

    if not ok_max or not ok_cur or type(max) ~= "number" or type(current) ~= "number" then
        return nil, nil, "fields"
    end

    if max ~= EXPECTED_MAX then
        return nil, nil, "max"
    end

    -- The name at header+0 is "object". If readstring is missing or
    -- fails, max == 2048 is still a strong enough signature.

    local ok_name, name = pcall(readstring, header, 6)

    if ok_name and type(name) == "string" and name ~= "" and name ~= "object" then
        return nil, nil, "name"
    end

    return current, max, nil
end

-- Create an object-table occupancy monitor.

function ObjectTable.new(config)
    config = config or {}

    next_instance_id = next_instance_id + 1

    local self = setmetatable({}, ObjectTable)

    if config.warn_at ~= nil then
        self.warn_at = config.warn_at
    else
        self.warn_at = DEFAULT_WARN_AT
    end

    if config.poll_interval_ms ~= nil then
        self.poll_interval_ms = config.poll_interval_ms
    else
        self.poll_interval_ms = DEFAULT_POLL_INTERVAL_MS
    end

    self.object_header_pointer =
        config.object_header_pointer or DEFAULT_OBJECT_HEADER_POINTER

    self.command = config.command or DEFAULT_COMMAND

    self.timer_id = nil
    self._sanity_logged = false
    self._last_logged_current = nil

    -- Phasor identifies timers by global function name rather than a
    -- closure, so each instance needs its own trampoline.

    self._timer_fn = string.format("__ObjectTable_%d_Poll", next_instance_id)

    _G[self._timer_fn] = function()
        return self:_poll()
    end

    return self
end

-- Log a near/full warning, throttled while occupancy stays in the same
-- band.

function ObjectTable:_maybe_warn(current, max)
    if current < self.warn_at then
        self._last_logged_current = nil
        return
    end

    local last = self._last_logged_current
    local at_cap = current >= max
    local climbed = last and (current >= last + RELLOG_STEP)

    if last and not climbed and not (at_cap and last < max) then
        return
    end

    self._last_logged_current = current

    local pct = math.floor((current * 100) / max)

    if at_cap then
        hprintf(string.format(
            "[object-table] WARNING: object table full: %d / %d. New objects (including player bipeds) will not spawn.",
            current,
            max
        ))
    else
        hprintf(string.format(
            "[object-table] WARNING: near object limit: %d / %d (%d%%). Clients may fail to spawn.",
            current,
            max,
            pct
        ))
    end
end

-- Timer callback. Always returns true so the poll keeps running.

function ObjectTable:_poll()
    local current, max, fail = read_occupancy(self.object_header_pointer)

    if fail then
        -- Between maps the header may not be valid yet. Keep polling.
        -- Log once so a wrong pointer is obvious, not every tick.

        if not self._sanity_logged then
            self._sanity_logged = true

            hprintf(string.format(
                "[object-table] WARNING: object header sanity check failed (%s, pointer 0x%X). Will retry.",
                fail,
                self.object_header_pointer
            ))
        end

        return true
    end

    self._sanity_logged = false
    self:_maybe_warn(current, max)

    return true
end

function ObjectTable:_start()
    if self.timer_id then
        removetimer(self.timer_id)
    end

    self.timer_id = registertimer(self.poll_interval_ms, self._timer_fn)
end

function ObjectTable:_stop()
    if self.timer_id then
        removetimer(self.timer_id)
        self.timer_id = nil
    end
end

function ObjectTable:on_script_load()
    self:_start()
end

function ObjectTable:on_script_unload()
    self:_stop()

    if self._timer_fn then
        _G[self._timer_fn] = nil
    end
end

function ObjectTable:on_game_end(stage)
    self:_stop()
end

-- Called from the consuming script's OnNewGame.
--
-- Re-arm the poll (on_game_end stopped it) and clear the last warning so
-- a new round that is still over the threshold warns again.

function ObjectTable:on_new_game(map)
    self._last_logged_current = nil
    self._sanity_logged = false
    self:_start()
end

-- Called from the consuming script's OnServerCommand.
--
-- Prints the live occupancy for the configured command and hides it from
-- the engine. Everything else passes through unchanged.

function ObjectTable:on_server_command(player, command)
    if not command or trim(command):lower() ~= self.command then
        return
    end

    local current, max, fail = read_occupancy(self.object_header_pointer)

    if fail then
        reply(player, string.format(
            "[object-table] could not read occupancy (%s, pointer 0x%X).",
            fail,
            self.object_header_pointer
        ))
    else
        local pct = math.floor((current * 100) / max)

        reply(player, string.format(
            "[object-table] %d / %d (%d%%).",
            current,
            max,
            pct
        ))
    end

    return false
end

return ObjectTable
