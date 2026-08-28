--[[
    checkpoint-progress.lua - reusable Phasor Race checkpoint progress module

    Polls each connected player's Race checkpoint-hit bitmask and tells them
    which checkpoint they need to hit next.

    The module also sends the first required checkpoint when a player joins.

    This is deliberately separate from race-checkpoints.lua. It does not
    know where checkpoints are stored, how netgame flags are promoted, or
    how a checkpoint index gets turned into a name. The track script provides
    a resolve_checkpoint_name() callback for that.

    This also leaves lap-complete behaviour with the track script. When the
    player has hit every checkpoint required for the current lap,
    resolve_checkpoint_name() receives nil and can decide what that means.
    For the normal Race behaviour, the track script wraps back to the first
    checkpoint.

    This is a MODULE, not a Phasor entry-point script. It does not define
    GetRequiredVersion() or the Phasor callbacks itself.

    Example:

        local CheckpointProgress = dofile(
            getprofilepath() .. "scripts\\modules\\checkpoint-progress.lua"
        )

        local progress = CheckpointProgress.new({
            resolve_checkpoint_name = function(checkpoint_index)
                local name = checkpoint_index
                    and track:checkpoint_name(checkpoint_index)

                return name or track:first_checkpoint_name()
            end,
        })

        function GetRequiredVersion()
            return 200
        end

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

    Multiple instances can be created in the same script. Each instance
    gets its own timer function for the same reason described in
    announcements.lua: Phasor identifies timers by a global function name,
    so a separate trampoline is required for each instance.

    CONFIGURATION

    Required:
      - resolve_checkpoint_name: function(checkpoint_index) -> string|nil

        Called with the next checkpoint index the player still needs to
        hit. If all required checkpoints have been hit, checkpoint_index is
        nil.

        Returning nil for a non-nil checkpoint index suppresses the message.

    Optional:
      - poll_interval_ms: defaults to 500ms.
      - race_globals_address: defaults to 0x639FA0.
      - player_checkpoint_mask_offset: defaults to 0x44.
      - max_checkpoint_index: defaults to 0x20.

    The memory offsets are for the Halo CE dedicated server binary and were
    confirmed during the Race checkpoint investigation. Only override them
    for a different server build after confirming the layout.
]]

local CheckpointProgress = {}

CheckpointProgress.__index = CheckpointProgress

-- Halo CE dedicated server binary constants.
-- See race-checkpoints.lua for the investigation behind these addresses.
local DEFAULT_RACE_GLOBALS_ADDRESS = 0x639FA0

-- Per-player checkpoint-hit mask.
--
-- race_globals contains the round-wide checkpoint mask at offset 0.
-- Each player also has a DWORD at race_globals + player * 4 + 0x44
-- containing the checkpoints that player has already hit.
--
-- Each bit corresponds to a checkpoint_index.
local DEFAULT_PLAYER_CHECKPOINT_MASK_OFFSET = 0x44

local DEFAULT_MAX_CHECKPOINT_INDEX = 0x20

local DEFAULT_POLL_INTERVAL_MS = 500

-- Lua in this environment doesn't provide bitwise operators, so implement
-- the AND operation using division and the remainder.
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

-- Find the lowest checkpoint index which exists in the round mask but
-- hasn't been set in the player's mask yet.
local function find_next_checkpoint_index(round_mask, player_mask, max_checkpoint_index)

    for bit_index = 0, max_checkpoint_index - 1 do

        local bit_value = 2 ^ bit_index

        if bit_band(round_mask, bit_value) ~= 0
            and bit_band(player_mask, bit_value) == 0 then

            return bit_index

        end

    end

    return nil

end

local next_instance_id = 0

-- Create a checkpoint-progress instance.
function CheckpointProgress.new(config)

    assert(
        config and type(config.resolve_checkpoint_name) == "function",
        "CheckpointProgress.new requires config.resolve_checkpoint_name (a function)"
    )

    next_instance_id = next_instance_id + 1

    local self = setmetatable({}, CheckpointProgress)

    self.resolve_checkpoint_name = config.resolve_checkpoint_name
    self.poll_interval_ms = config.poll_interval_ms or DEFAULT_POLL_INTERVAL_MS
    self.race_globals_address = config.race_globals_address or DEFAULT_RACE_GLOBALS_ADDRESS
    self.player_checkpoint_mask_offset =
        config.player_checkpoint_mask_offset or DEFAULT_PLAYER_CHECKPOINT_MASK_OFFSET
    self.max_checkpoint_index =
        config.max_checkpoint_index or DEFAULT_MAX_CHECKPOINT_INDEX

    self.player_masks = {} -- player -> last-seen checkpoint-hit mask
    self.timer_id = nil

    -- Phasor identifies timers by global function name rather than a
    -- closure, so each instance needs its own trampoline.
    self._timer_fn = string.format(
        "__CheckpointProgress_%d_Timer",
        next_instance_id
    )

    _G[self._timer_fn] = function()
        return self:_poll()
    end

    return self

end

-- Tell a player which checkpoint they need to hit next.
function CheckpointProgress:_tell_next(player, round_mask, player_mask)

    -- The round mask is zero before the Race checkpoint data has been
    -- built. Don't guess a checkpoint during that window.
    if round_mask == 0 then

        return

    end

    local next_index = find_next_checkpoint_index(
        round_mask,
        player_mask,
        self.max_checkpoint_index
    )

    local name = self.resolve_checkpoint_name(next_index)

    if name then

        pcall(
            privatesay,
            player,
            string.format("Next checkpoint: %s", name)
        )

    end

end

-- Check each player's checkpoint-hit mask for changes.
--
-- This deliberately reacts to ANY change, not only an increase.
--
-- When the player completes the final checkpoint of a lap, the engine
-- resets their checkpoint mask for the next lap. By the time the next
-- poll runs, this can appear as a decrease rather than an increase.
-- Checking only for growth would therefore miss the lap-complete
-- transition and the message for the first checkpoint of the next lap.
function CheckpointProgress:_poll()

    local round_mask = readdword(self.race_globals_address)

    for player = 0, 15 do

        if getplayer(player) and getplayerobject(player) then

            local ok, mask = pcall(
                readdword,
                self.race_globals_address
                    + player * 4
                    + self.player_checkpoint_mask_offset
            )

            if ok then

                local previous_mask = self.player_masks[player] or 0

                if mask ~= previous_mask then

                    self:_tell_next(player, round_mask, mask)

                    self.player_masks[player] = mask

                end

            end

        end

    end

    return true -- Keep the timer running.

end

-- Round-scoped timer. Stop it at the end of the game rather than polling
-- during the carnage report/map-vote screen.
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

end

-- Called from the consuming script's OnScriptLoad.
--
-- Start here as well as in on_new_game() so loading the script during an
-- active round still starts polling.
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
-- Seed the stored mask with the player's current value before polling.
-- Otherwise the first poll would look like progress from zero and could
-- report a checkpoint the player has already passed.
function CheckpointProgress:on_player_join(player)

    local round_mask = readdword(self.race_globals_address)

    local ok, mask = pcall(
        readdword,
        self.race_globals_address
            + player * 4
            + self.player_checkpoint_mask_offset
    )

    if ok then

        self.player_masks[player] = mask

        self:_tell_next(player, round_mask, mask)

    end

end

-- Called from the consuming script's OnPlayerLeave.
--
-- Remove the stored mask so a player joining later in the same slot does
-- not inherit the previous player's checkpoint state.
function CheckpointProgress:on_player_leave(player)

    self.player_masks[player] = nil

end

-- Called from the consuming script's OnNewGame.
--
-- Checkpoint masks are round-specific, so discard the previous values
-- before starting the new round.
function CheckpointProgress:on_new_game(map)

    self.player_masks = {}

    self:_start()

end

return CheckpointProgress
