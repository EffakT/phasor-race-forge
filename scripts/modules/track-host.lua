--[[
    track-host.lua - reusable Phasor module that fans one script's
    callbacks out to several instances.

    Phasor allows one of each callback per script (OnServerChat,
    OnObjectInteraction, OnNewGame, ...). A track that composes several
    modules used to write those globals by hand and call every instance
    that cares. This module replaces that boilerplate: add instances,
    bind, stop writing hook bodies.

    Modules already name methods on_server_chat, on_object_interaction,
    etc. -- that is the declaration. There is no extra events = {...}
    table. Add order is dispatch order. Missing methods are skipped.

    This file is a MODULE, not a runnable Phasor script -- it defines no
    GetRequiredVersion()/OnScriptLoad(), so Phasor will not load it
    directly.

    HOW TO IMPORT
    =============
    See race-checkpoints.lua's file header for the full explanation of why
    plain dofile/getprofilepath() is the right way to load a module here.

        local TrackHost = dofile(getprofilepath() .. "scripts\\modules\\track-host.lua")
        local host = TrackHost.new()
        host:add(track)
        host:add(progress)
        host:bind()

        function GetRequiredVersion() return 200 end

    GetRequiredVersion stays in the track file -- Phasor requires it.
    Cross-module config stays there too (race_track = track). Bind writes
    the Phasor globals while the script is loading, the same moment
    `function OnNewGame` used to. Do not wait until OnScriptLoad;
    Phasor has already looked up the callbacks by then.

    Modules are added explicitly. .new() does not self-register, so add
    order stays visible in the track file. Dispatch is not wrapped in
    pcall -- today's hooks were not, and OnClientUpdate is 30 Hz per
    player. Only hooks Phasor actually calls are on the whitelist.

    CONFIG OPTIONS (the table passed to TrackHost.new)
    ====================================================
    None. TrackHost.new() takes no table. Config lives on the module
    instances you add, not on the host.

    DISPATCH
    ========
    Fire-and-forget (OnNewGame, OnClientUpdate, join/leave, load/unload):
    call every subscriber, ignore returns.

    Veto (OnObjectInteraction, OnServerChat, OnServerCommand): if any
    returns false, return false and stop. nil continues. Chat used to
    run both handlers then OR; short-circuit is fine because nav / navs
    cannot both match.

    Phasor gives each script its own lua_State, so _G is that script's
    globals -- same table `function OnNewGame` would write.

    WHITELIST
    =========
    Extend HOOKS below when a module grows a new Phasor callback:

      OnScriptLoad / OnScriptUnload / OnNewGame / OnGameEnd
      OnClientUpdate / OnPlayerJoin / OnPlayerLeave
      OnObjectInteraction / OnServerChat / OnServerCommand
]]

local TrackHost = {}
TrackHost.__index = TrackHost

-- Phasor global name -> instance method. veto = stop and return false
-- when a subscriber returns false.
local HOOKS = {
    {global = "OnScriptLoad",        method = "on_script_load",        veto = false},
    {global = "OnScriptUnload",      method = "on_script_unload",      veto = false},
    {global = "OnNewGame",           method = "on_new_game",           veto = false},
    {global = "OnGameEnd",           method = "on_game_end",           veto = false},
    {global = "OnClientUpdate",      method = "on_client_update",      veto = false},
    {global = "OnPlayerJoin",        method = "on_player_join",        veto = false},
    {global = "OnPlayerLeave",       method = "on_player_leave",       veto = false},
    {global = "OnObjectInteraction", method = "on_object_interaction", veto = true},
    {global = "OnServerChat",        method = "on_server_chat",        veto = true},
    {global = "OnServerCommand",     method = "on_server_command",     veto = true},
}

--- Create an empty host. Call add() for each instance, then bind().
---@return table host
function TrackHost.new()
    local self = setmetatable({}, TrackHost)
    self._lists = {}
    for i = 1, #HOOKS do
        self._lists[HOOKS[i].method] = {}
    end
    return self
end

--- Subscribe an instance to every whitelist hook it actually implements.
--- Nil is ignored so a commented-out local can stay in the add list.
--- Add order is dispatch order.
---@param instance table|nil
function TrackHost:add(instance)
    if instance == nil then
        return
    end
    for i = 1, #HOOKS do
        local hook = HOOKS[i]
        local fn = instance[hook.method]
        if type(fn) == "function" then
            local list = self._lists[hook.method]
            list[#list + 1] = {instance = instance, fn = fn}
        end
    end
end

--- Write _G.OnNewGame etc. only for hooks that have at least one
--- subscriber. Each bound function is a tight loop over that hook's
--- list -- no scanning every module every tick.
function TrackHost:bind()
    for i = 1, #HOOKS do
        local hook = HOOKS[i]
        local list = self._lists[hook.method]
        if #list > 0 then
            if hook.veto then
                _G[hook.global] = function(...)
                    for j = 1, #list do
                        local entry = list[j]
                        if entry.fn(entry.instance, ...) == false then
                            return false
                        end
                    end
                end
            else
                _G[hook.global] = function(...)
                    for j = 1, #list do
                        local entry = list[j]
                        entry.fn(entry.instance, ...)
                    end
                end
            end
        end
    end
end

return TrackHost
