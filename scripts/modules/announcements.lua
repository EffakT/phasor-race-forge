--[[
    announcements.lua - reusable Phasor chat announcement module

    Generic announcement module. Sends configured messages when a player
    joins, when a new round starts, and/or at a regular interval.

    This module has no knowledge of Race, checkpoints, tracks, or any other
    gametype-specific behaviour. It can be used by any Phasor script that
    needs periodic or join announcements.

    This is a MODULE, not a Phasor entry-point script. It does not define
    GetRequiredVersion() or any of the Phasor callbacks itself, so it must
    be loaded by another script with dofile().

    Example:

        local Announcements = dofile(
            getprofilepath() .. "scripts\\modules\\announcements.lua"
        )

        local announcer = Announcements.new({
            messages = {
                {
                    text = "Welcome!",
                    on_join = true,
                    on_game_start = true,
                    on_interval = false,
                },
                {
                    text = "Type 'navs' for checkpoint locations.",
                    on_join = false,
                    on_game_start = false,
                    on_interval = true,
                },
            },
        })

        function GetRequiredVersion()
            return 200
        end

        function OnScriptLoad(processId, game, persistent)
            announcer:on_script_load()
        end

        function OnScriptUnload()
            announcer:on_script_unload()
        end

        function OnNewGame(map)
            announcer:on_new_game(map)
        end

        function OnGameEnd(stage)
            announcer:on_game_end(stage)
        end

        function OnPlayerJoin(player)
            announcer:on_player_join(player)
        end

    Multiple instances can be created in the same script.

    Each instance gets its own timer function because Phasor's
    registertimer()/removetimer() API identifies timers by a global
    function name rather than by a Lua closure. The generated global
    trampoline keeps instances independent.

    CONFIGURATION

    Required:
      - messages: table of message definitions.

        Each message can enable any combination of:

          on_join
            Sends the message privately to the player who joins.

          on_game_start
            Broadcasts the message when a new round starts.

          on_interval
            Adds the message to the rotating interval announcements.

    Optional:
      - interval_ms: interval between announcements. Defaults to 180000ms
        (3 minutes).

    Interval messages are sent in the order they appear in the messages
    table and wrap back to the first message after the last one.
]]

local Announcements = {}

Announcements.__index = Announcements

local DEFAULT_INTERVAL_MS = 180000

-- Get the messages enabled for a particular trigger.
local function messages_for(messages, trigger)

    local matched = {}

    for _, entry in ipairs(messages) do

        if entry[trigger] then

            matched[#matched + 1] = entry.text

        end

    end

    return matched

end

local next_instance_id = 0

-- Create an announcements instance.
function Announcements.new(config)

    assert(config and config.messages, "Announcements.new requires config.messages")

    next_instance_id = next_instance_id + 1

    local self = setmetatable({}, Announcements)

    self.messages = config.messages
    self.interval_ms = config.interval_ms or DEFAULT_INTERVAL_MS
    self.timer_id = nil
    self.index = 0 -- Only advanced by the interval timer.

    -- Phasor identifies timers by global function name rather than a
    -- closure, so each instance needs its own trampoline.
    self._timer_fn = string.format("__Announcements_%d_Timer", next_instance_id)

    _G[self._timer_fn] = function()
        return self:_broadcast_next()
    end

    return self

end

-- Broadcast a message to all players.
function Announcements:_broadcast_to_all_players(message)

    pcall(say, message)

end

-- Broadcast the next interval message.
function Announcements:_broadcast_next()

    local eligible = messages_for(self.messages, "on_interval")

    if #eligible > 0 then

        self.index = (self.index % #eligible) + 1

        self:_broadcast_to_all_players(eligible[self.index])

    end

    return true -- Keep the timer running.

end

-- Start the interval timer.
--
-- Always remove the existing timer first. registertimer() does not replace
-- an existing timer with the same function name, so starting twice without
-- doing this would leave multiple timers running.
function Announcements:_start()

    if self.timer_id then

        removetimer(self.timer_id)

    end

    self.timer_id = registertimer(self.interval_ms, self._timer_fn)

end

function Announcements:_stop()

    if self.timer_id then

        removetimer(self.timer_id)

        self.timer_id = nil

    end

end

-- Called from the consuming script's OnScriptLoad.
--
-- Start the timer here as well as in on_new_game() so a script loaded
-- during an active round still gets its interval announcements.
function Announcements:on_script_load()

    self:_start()

end

-- Called from the consuming script's OnScriptUnload.
function Announcements:on_script_unload()

    self:_stop()

end

-- Called from the consuming script's OnGameEnd.
--
-- Stop the timer when the round ends. Otherwise interval announcements
-- continue during the carnage report/map-vote period.
function Announcements:on_game_end(stage)

    self:_stop()

end

-- Called from the consuming script's OnPlayerJoin.
--
-- Send all on_join messages to the joining player only.
function Announcements:on_player_join(player)

    for _, text in ipairs(messages_for(self.messages, "on_join")) do

        pcall(privatesay, player, text)

    end

end

-- Called from the consuming script's OnNewGame.
--
-- Send the round-start messages immediately, then re-arm the interval
-- timer for the new round.
function Announcements:on_new_game(map)

    for _, text in ipairs(messages_for(self.messages, "on_game_start")) do

        self:_broadcast_to_all_players(text)

    end

    self:_start()

end

return Announcements