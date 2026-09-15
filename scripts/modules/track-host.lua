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
    player.

    CONFIG OPTIONS (the table passed to TrackHost.new)
    ====================================================
    None. TrackHost.new() takes no table. Config lives on the module
    instances you add, not on the host.

    DISPATCH
    ========
    Fire-and-forget (OnNewGame, OnClientUpdate, join/leave, load/unload,
    spawn, kill, object-created): call every subscriber, ignore returns.

    Veto (OnObjectInteraction, OnServerCommand, vehicle entry/eject,
    and the other "return false to block" hooks): if any returns false,
    return false and stop. nil continues.

    Replace (OnTeamDecision, OnWeaponAssignment, OnObjectCreationAttempt,
    OnNameRequest, OnServerChat, OnDamageApplication): call every
    subscriber; false still vetoes; otherwise the last non-nil return
    (up to three values) is forwarded. 0 counts as set, so a Red team
    return of 0 is not dropped.

    Phasor gives each script its own lua_State, so _G is that script's
    globals -- same table `function OnNewGame` would write.

    CALLBACKS
    =========
    Every Phasor callback in scripts/references/template.lua. Bind only
    writes a global when at least one subscriber implements that method.
    GetRequiredVersion is not a callback and stays in the track file.
]]

local TrackHost = {}
TrackHost.__index = TrackHost

-- Phasor global name -> instance method.
-- mode "forget" = call all, ignore returns
-- mode "veto"   = stop and return false when a subscriber returns false
-- mode "replace"= veto on false, else forward last non-nil return
local HOOKS = {
    {global = "OnScriptLoad",              method = "on_script_load",               mode = "forget"},
    {global = "OnScriptUnload",            method = "on_script_unload",             mode = "forget"},
    {global = "OnNewGame",                 method = "on_new_game",                  mode = "forget"},
    {global = "OnGameEnd",                 method = "on_game_end",                  mode = "forget"},
    {global = "OnClientUpdate",            method = "on_client_update",             mode = "forget"},
    {global = "OnPlayerJoin",              method = "on_player_join",               mode = "forget"},
    {global = "OnPlayerLeave",             method = "on_player_leave",              mode = "forget"},
    {global = "OnPlayerKill",              method = "on_player_kill",               mode = "forget"},
    {global = "OnKillMultiplier",          method = "on_kill_multiplier",           mode = "forget"},
    {global = "OnPlayerSpawn",             method = "on_player_spawn",              mode = "forget"},
    {global = "OnPlayerSpawnEnd",          method = "on_player_spawn_end",          mode = "forget"},
    {global = "OnObjectCreation",          method = "on_object_creation",           mode = "forget"},
    {global = "OnDamageLookup",            method = "on_damage_lookup",             mode = "forget"},

    {global = "OnServerChat",              method = "on_server_chat",               mode = "replace"},
    {global = "OnServerCommand",           method = "on_server_command",            mode = "veto"},
    {global = "OnServerCommandAttempt",    method = "on_server_command_attempt",    mode = "veto"},
    {global = "OnBanCheck",                method = "on_ban_check",                 mode = "veto"},
    {global = "OnWeaponReload",            method = "on_weapon_reload",             mode = "veto"},
    {global = "OnObjectInteraction",       method = "on_object_interaction",        mode = "veto"},
    {global = "OnTeamChange",              method = "on_team_change",               mode = "veto"},
    {global = "OnDamageApplication",       method = "on_damage_application",        mode = "replace"},
    {global = "OnVehicleEntry",            method = "on_vehicle_entry",             mode = "veto"},
    {global = "OnVehicleEject",            method = "on_vehicle_eject",             mode = "veto"},

    {global = "OnNameRequest",             method = "on_name_request",              mode = "replace"},
    {global = "OnWeaponAssignment",        method = "on_weapon_assignment",         mode = "replace"},
    {global = "OnObjectCreationAttempt",   method = "on_object_creation_attempt",    mode = "replace"},
    {global = "OnTeamDecision",            method = "on_team_decision",             mode = "replace"},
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
            local mode = hook.mode
            if mode == "veto" then
                _G[hook.global] = function(...)
                    for j = 1, #list do
                        local entry = list[j]
                        if entry.fn(entry.instance, ...) == false then
                            return false
                        end
                    end
                end
            elseif mode == "replace" then
                _G[hook.global] = function(...)
                    local ra, rb, rc
                    local had = false
                    for j = 1, #list do
                        local entry = list[j]
                        local a, b, c = entry.fn(entry.instance, ...)
                        if a == false then
                            return false
                        end
                        if a ~= nil then
                            ra, rb, rc = a, b, c
                            had = true
                        end
                    end
                    if had then
                        return ra, rb, rc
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
