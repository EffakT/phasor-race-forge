--[[
    dynamic-race-laps.lua - reusable Phasor module that sets Race's
    score_limit from player-count bands.

    Phasor port of HRL LapLimitManager's dynamic bands (EffakT), itself
    based on Chalwk's dynamic_race_laps.lua (MIT):

    https://github.com/EffakT/HRL-SAPP-LUA-Script

    The grinding / vote / chat-command pieces of HRL are not here -- this
    is bands only. On leave, if the new band would land on a score already
    reached, the write is raised to highest team score + 1 ("next lap
    wins"). HRL only did that on grind-stop; this module does it on an
    ordinary leave too. Highest is max of all 16 race_globals+0x88 team-
    score dwords (HRL only reads red/blue; FFA uses unique teams 0-15).

    SAPP has `scorelimit N`. Retail haloded.exe does not. This module
    writedword GAMETYPE_BASE+0x58 -- the same dword
    CheckRaceCheckpointIsNext and ProcessRaceTeamScores compare.

    Writes the loaded engine copy only. Selected / staging / the network
    game-info blob are left alone on purpose: client HUD cannot refresh
    mid-round (LoadGameEngineFromVariant runs at join/map start), so
    advertising a new cap on message 0x21 would show a number the HUD
    never picks up. Chat and the join whisper are how players hear the
    live cap.

    If the same track also uses gametype-race.lua, omit score_limit there
    so this module owns the field.

    This file is a MODULE, not a runnable Phasor script -- it defines no
    GetRequiredVersion()/OnScriptLoad(), so Phasor will not load it
    directly.

    HOW TO IMPORT
    =============
    See race-checkpoints.lua's file header for the full explanation of why
    plain dofile/getprofilepath() is the right way to load a module here.

        local DynamicRaceLaps = dofile(getprofilepath() .. "scripts\\modules\\dynamic-race-laps.lua")

        local dynamic_laps = DynamicRaceLaps.new({
            lap_limits = {
                {min_players = 1,  max_players = 4,  lap_limit = 3},
                {min_players = 5,  max_players = 8,  lap_limit = 6},
                {min_players = 9,  max_players = 12, lap_limit = 9},
                {min_players = 13, max_players = 16, lap_limit = 12},
            },
        })

        function GetRequiredVersion() return 200 end
        function OnScriptLoad(processId, game, persistent) dynamic_laps:on_script_load() end
        function OnScriptUnload() dynamic_laps:on_script_unload() end
        function OnNewGame(map) dynamic_laps:on_new_game(map) end
        function OnGameEnd(stage) dynamic_laps:on_game_end(stage) end
        function OnPlayerJoin(player) dynamic_laps:on_player_join(player) end
        function OnPlayerLeave(player) dynamic_laps:on_player_leave(player) end

    OnScriptLoad, OnNewGame, OnPlayerJoin, and OnPlayerLeave apply the
    band. OnGameEnd forgets the round's remembered limit. OnScriptUnload
    restores the pre-module snapshot of score_limit if this instance
    wrote it.

    CONFIG OPTIONS (the table passed to DynamicRaceLaps.new)
    ==========================================================
    Required:
      - lap_limits (table): ordered list of
        {min_players, max_players, lap_limit}. First match wins. Same
        named-key tables as nav_points / spawn points. min/max are
        inclusive. lap_limit is 1-255. A player count that sits in no
        band is a no-op. No array at all is also a no-op -- there is no
        built-in map list or profile fallback.
    Optional (default shown):
      - enabled (true) -- false writes nothing.
      - announce (true) -- server chat when the cap actually changes.
        announce_changes is accepted as an alias.
      - message ("Score limit changed to %s lap%s") -- first %s is the
        lap count, second is "" or "s".
      - debug_log (false) -- logs player count and each score_limit write.

    Player count is slots 0-15 where getplayer() succeeds. On leave the
    departing player is excluded so the band is chosen for who remains.

    The matching band is written as a dword at GAMETYPE_BASE+0x58 only --
    the live win condition. The same value is not rewritten or
    re-announced. Join and round-start use the band as-is. Join whispers
    the current lap cap.

    BACKGROUND -- Ghidra on this retail binary. score_limit is
    GAMETYPE_BASE+0x58 (0x671398). Client HUD reads halo.exe
    0x6F1C88+0x58, filled once by LoadGameEngineFromVariant at join/map
    start from the networked blob. Mid-round band changes stay off that
    blob on purpose.

    Team scores: race_globals 0x639FA0 + 0x88, 16 dwords. FFA uses unique
    teams 0-15, so all slots are scanned.
]]

local DynamicRaceLaps = {}

DynamicRaceLaps.__index = DynamicRaceLaps

local GAMETYPE_BASE = 0x671340
local SCORE_LIMIT_OFFSET = 0x58
local GAMETYPE_GAME_OFFSET = 0x30
local RACE_GAMETYPE = 5
local RACE_GLOBALS = 0x639FA0
local TEAM_SCORE_OFFSET = 0x88
local TEAM_SCORE_COUNT = 16
local MAX_PLAYER_INDEX = 15
local MIN_LAPS = 1
local MAX_LAPS = 255

local DEFAULT_MESSAGE = "Score limit changed to %s lap%s"
local NEXT_LAP_WINS_MESSAGE = "The race will end on the next completed lap."

local function write_score_limit(limit)
    writedword(GAMETYPE_BASE + SCORE_LIMIT_OFFSET, limit)
end

local function warn(reason)
    hprintf("[dynamic-race-laps] WARNING: " .. reason)
end

local function is_integer(value)
    return type(value) == "number" and value == math.floor(value)
end

local function is_race_gametype()
    local ok, value = pcall(readbyte, GAMETYPE_BASE + GAMETYPE_GAME_OFFSET)
    return ok and value == RACE_GAMETYPE
end

local function parse_bracket(entry, label)
    if type(entry) ~= "table" then
        warn(label .. " is not a table, ignored.")
        return nil
    end

    local min_n = entry.min_players or entry.min or entry[1]
    local max_n = entry.max_players or entry.max or entry[2]
    local laps = entry.lap_limit or entry.laps or entry.limit or entry[3]

    if not is_integer(min_n) or min_n < 0 then
        warn(label .. " min_players is not an integer >= 0, ignored.")
        return nil
    end

    if not is_integer(max_n) or max_n < min_n then
        warn(label .. " max_players is not an integer >= min_players, ignored.")
        return nil
    end

    if not is_integer(laps) or laps < MIN_LAPS or laps > MAX_LAPS then
        warn(string.format(
            "%s lap_limit is not an integer in range %d-%d, ignored.",
            label,
            MIN_LAPS,
            MAX_LAPS
        ))
        return nil
    end

    return {
        min_players = min_n,
        max_players = max_n,
        lap_limit = laps,
    }
end

local function parse_brackets(list, label)
    if type(list) ~= "table" then
        warn(label .. " is not a table, ignored.")
        return {}
    end

    local parsed = {}

    for i = 1, #list do
        local bracket = parse_bracket(
            list[i],
            string.format("%s[%d]", label, i)
        )

        if bracket then
            parsed[#parsed + 1] = bracket
        end
    end

    return parsed
end

local function count_players(exclude_player)
    local n = 0

    for player = 0, MAX_PLAYER_INDEX do
        if player ~= exclude_player then
            local ok, slot = pcall(getplayer, player)

            if ok and slot then
                n = n + 1
            end
        end
    end

    return n
end

--- HRL reads red/blue only. FFA uses unique teams 0-15, so all
--- sixteen aTeam_score slots are scanned. Same field
--- ProcessRaceTeamScores compares to score_limit.

local function highest_team_score()
    local highest = 0
    local base = RACE_GLOBALS + TEAM_SCORE_OFFSET

    for i = 0, TEAM_SCORE_COUNT - 1 do
        local ok, score = pcall(readdword, base + i * 4)

        if ok and type(score) == "number" and score > highest then
            highest = score
        end
    end

    return highest
end

local function find_laps(brackets, player_count)
    if not brackets then
        return nil
    end

    for i = 1, #brackets do
        local band = brackets[i]

        if player_count >= band.min_players and player_count <= band.max_players then
            return band.lap_limit
        end
    end

    return nil
end

local KNOWN_CONFIG_KEYS = {
    enabled = true,
    announce = true,
    announce_changes = true,
    message = true,
    lap_limits = true,
    brackets = true,
    debug_log = true,
}

--- Creates a new dynamic-race-laps instance. See the file header for
--- config options. No lap_limits array is a no-op.
---@param config table|nil
---@return table instance
function DynamicRaceLaps.new(config)
    config = config or {}

    local self = setmetatable({}, DynamicRaceLaps)

    self.enabled = config.enabled
    if self.enabled == nil then
        self.enabled = true
    end

    self.announce = config.announce
    if self.announce == nil then
        self.announce = config.announce_changes
    end
    if self.announce == nil then
        self.announce = true
    end

    self.message = config.message or DEFAULT_MESSAGE
    self.debug_log = config.debug_log or false

    local lap_limits = config.lap_limits
    if lap_limits == nil then
        lap_limits = config.brackets
    end

    if lap_limits ~= nil then
        self.lap_limits = parse_brackets(lap_limits, "lap_limits")
    else
        self.lap_limits = nil
    end

    for key in pairs(config) do
        if not KNOWN_CONFIG_KEYS[key] then
            warn(tostring(key) .. " is not a recognized config key, ignored.")
        end
    end

    self._active = false
    self._current_limit = nil
    self._original_snapshotted = false
    self._original_score_limit = nil

    return self
end

function DynamicRaceLaps:_log(fmt, ...)
    if self.debug_log then
        hprintf("[dynamic-race-laps] " .. string.format(fmt, ...))
    end
end

function DynamicRaceLaps:_say(text)
    pcall(say, text)
end

function DynamicRaceLaps:_tell(player, text)
    pcall(privatesay, player, text)
end

function DynamicRaceLaps:_resolve_limit(player_count)
    return find_laps(self.lap_limits, player_count)
end

function DynamicRaceLaps:_announce_limit(limit)
    if not self.announce then
        return
    end

    local plural = ""

    if limit ~= 1 then
        plural = "s"
    end

    local ok, text = pcall(string.format, self.message, limit, plural)

    if ok then
        self:_say(text)
    else
        warn("message format failed: " .. tostring(text))
    end
end

function DynamicRaceLaps:_write_limit(limit, next_lap_wins)
    if not limit or limit == self._current_limit then
        return
    end

    local address = GAMETYPE_BASE + SCORE_LIMIT_OFFSET
    local before = readdword(address)

    if not self._original_snapshotted then
        self._original_score_limit = before
        self._original_snapshotted = true
    end

    self._current_limit = limit

    write_score_limit(limit)

    if before ~= limit then
        self:_log("score_limit: %d -> %d", before, limit)
        self:_announce_limit(limit)
    end

    if next_lap_wins and self.announce then
        self:_say(NEXT_LAP_WINS_MESSAGE)
    end
end

--- Apply the matched band. On leave, never lower onto a reached score.

function DynamicRaceLaps:_update(exclude_player)
    if not self.enabled or not self._active then
        return
    end

    local player_count = count_players(exclude_player)
    local limit = self:_resolve_limit(player_count)
    local next_lap_wins = false

    if limit ~= nil
        and exclude_player ~= nil
        and self._current_limit ~= nil
        and limit < self._current_limit then

        local highest = highest_team_score()

        if highest >= limit then
            local raised = highest + 1

            if raised > MAX_LAPS then
                raised = MAX_LAPS
            end

            self:_log(
                "leave would lower to %d with highest %d; next lap wins at %d",
                limit,
                highest,
                raised
            )

            limit = raised
            next_lap_wins = true
        end
    end

    self:_log(
        "players=%d limit=%s current=%s",
        player_count,
        tostring(limit),
        tostring(self._current_limit)
    )

    self:_write_limit(limit, next_lap_wins)
end

--- Call from the consuming script's OnScriptLoad. Applies the band if
--- the loaded variant is Race.

function DynamicRaceLaps:on_script_load()
    if self.enabled and is_race_gametype() then
        self._active = true
        self:_update()
    end
end

--- Call from the consuming script's OnNewGame. Forgets the previous
--- round's remembered limit and applies the band for the current count.
---@param map string

function DynamicRaceLaps:on_new_game(map)
    self._current_limit = nil
    self._active = self.enabled and is_race_gametype()

    if self._active then
        self:_update()
    end
end

--- Call from the consuming script's OnGameEnd. Stops applying until the
--- next OnNewGame.

function DynamicRaceLaps:on_game_end(stage)
    self._active = false
    self._current_limit = nil
end

--- Call from the consuming script's OnPlayerJoin. Applies the band, then
--- whispers the current cap to the joiner.

function DynamicRaceLaps:on_player_join(player)
    self:_update()

    if not self._active or not self._current_limit then
        return
    end

    local plural = ""

    if self._current_limit ~= 1 then
        plural = "s"
    end

    self:_tell(player, string.format(
        "This race is set to %d lap%s.",
        self._current_limit,
        plural
    ))
end

--- Call from the consuming script's OnPlayerLeave. Applies the band for
--- who remains; may raise to next-lap-wins instead of lowering onto a
--- reached score.

function DynamicRaceLaps:on_player_leave(player)
    if not self._active then
        return
    end

    self:_update(player)
end

--- Call from the consuming script's OnScriptUnload. Restores score_limit
--- to the value captured before this instance's first write.

function DynamicRaceLaps:on_script_unload()
    if self._original_snapshotted then
        write_score_limit(self._original_score_limit)
        self:_log("unload restore score_limit=%d", self._original_score_limit)
    end

    self._original_snapshotted = false
    self._original_score_limit = nil
    self._current_limit = nil
    self._active = false
end

return DynamicRaceLaps
