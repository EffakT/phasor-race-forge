--[[
    fall-damage-toggle.lua - reusable Phasor module that blocks
    fall/distance damage except below a configurable deathplane Z, so a
    player who falls off the map can still die instead of falling forever.

    OnDamageApplication returns false for matching jpt! tags. Below
    deathplane_z the hit is let through -- same role as a scenario kill
    volume, owned here because this module already owns the block
    decision. Default tag_names is only globals\distance, the tag that
    can kill. globals\falling is the survivable "landed hard" hit and
    is left out so landing still stings.

    This file is a MODULE, not a runnable Phasor script -- it defines no
    GetRequiredVersion()/OnScriptLoad(), so Phasor will not load it
    directly.

    HOW TO IMPORT
    =============
    See race-checkpoints.lua's file header for the full explanation of why
    plain dofile/getprofilepath() is the right way to load a module here.

        local FallDamageToggle = dofile(getprofilepath() .. "scripts\\modules\\fall-damage-toggle.lua")

        local fall_damage = FallDamageToggle.new({
            deathplane_z = 47,
        })

        function GetRequiredVersion() return 200 end
        function OnScriptLoad(processId, game, persistent) fall_damage:on_script_load() end
        function OnNewGame(map) fall_damage:on_new_game(map) end
        function OnDamageApplication(receiver, causer, mapId, location, backtap)
            return fall_damage:on_damage_application(receiver, causer, mapId, location, backtap)
        end

    Both OnScriptLoad and OnNewGame are required -- see WHY BOTH HOOKS
    below. OnDamageApplication is the veto: false blocks the hit, nil
    leaves it alone.

    CONFIG OPTIONS (the table passed to FallDamageToggle.new)
    ===========================================================
    Optional (default shown):
      - deathplane_z (nil) -- world Z at or below which matching damage
        is let through. Omit or nil to block unconditionally. 0 is a
        real height and still counts as set.
      - tag_names ({"globals\\distance"}) -- jpt! tag paths treated as
        fall damage. Default is only the tag that can kill.
        globals\falling is the survivable "landed hard" hit -- leave it
        out so landing still stings. Add it here only if a track wants
        that blocked too. An empty list is a no-op.
      - debug_log (false) -- logs each block/allow decision (receiver,
        tag, whether the deathplane let it through).

    WHY BOTH HOOKS (OnScriptLoad AND OnNewGame)
    ============================================
    Tag ids are per-map-load, not stable across rounds -- the same
    gettagid timing as template.lua and the portal/flinger marker
    lookups. OnNewGame is when the tag table is settled. OnNewGame
    alone leaves this instance with an empty id set after a mid-round
    sv_script_reload until the next round. OnScriptLoad retries the
    lookup so a reload can start blocking immediately if tags are
    already in. A cold-start OnScriptLoad can run before the tag table
    is ready, so failures there are silent. Warnings fire from
    OnNewGame.

    WHY OnDamageApplication ALONE -- NO OnDamageLookup
    ====================================================
    OnDamageApplication can already return false to block a hit (see
    scripts/references/template.lua). The separate OnDamageLookup +
    odl_multiplier(0) path is not needed. One hook, one decision.

    BACKGROUND -- live-tested against this retail binary.
    Offset-zeroing (getplayer()+0xF0/+0x164 every tick, from a Phasor
    Super Jump script) was tried and rejected: a real 1.0/1.0 hit went
    through on globals\falling while it was active, and it caused
    worsening server/client position desync (drift past 60 world units).

    Two real jpt! tags are both involved, not one:
      - globals\falling  -- minor, always-survivable "landed hard"
        (observed exactly 1.0 shield / 1.0 body).
      - globals\distance -- the tag that can kill from a fall.
        Confirmed via a live OnPlayerKill mode=1 ("Fall damage") event
        on an ordinary on-map fall, not a void death.

    Default tag_names is distance only. Both exist; only distance is
    blocked unless a track adds falling.

    DEATHPLANE_Z
    ============
    globals\distance is the same tag for a survivable on-map fall and
    for falling forever off the map. OnDamageApplication's arguments
    cannot tell those apart. Unconditional block means a player who
    leaves the map never dies. deathplane_z lets the hit through at or
    below that world Z.

    KNOWN LIMITATION -- VEHICLE FALL DAMAGE
    ========================================
    During testing, globals\distance also fired (repeatedly, 0 damage
    in readbacks) for what appeared to be a vehicle, not a biped --
    consistent with CE vehicles not taking conventional fall damage.
    This module does not check receiver class. If a map deals real
    vehicle damage through these tags, distinguish by tag class then;
    not done here because it was never observed happening.
]]

local FallDamageToggle = {}
FallDamageToggle.__index = FallDamageToggle

local TAG_CLASS = "jpt!"

-- Only the lethal tag. globals\falling is real (1.0/1.0 "landed hard")
-- but left out so landing still stings.
local DEFAULT_TAG_NAMES = {
    "globals\\distance",
}

local function copy_tag_names(tag_names)
    local out = {}
    for i = 1, #tag_names do
        out[i] = tag_names[i]
    end
    return out
end

--- Creates a new fall-damage-toggle instance. See the file header for
--- config options. An empty tag_names list is a no-op.
---@param config table|nil
---@return table instance
function FallDamageToggle.new(config)
    config = config or {}

    local self = setmetatable({}, FallDamageToggle)

    self.deathplane_z = config.deathplane_z
    self.debug_log = config.debug_log or false

    if config.tag_names ~= nil then
        self.tag_names = copy_tag_names(config.tag_names)
    else
        self.tag_names = copy_tag_names(DEFAULT_TAG_NAMES)
    end

    -- tag id -> tag name, resolved each OnScriptLoad / OnNewGame.
    self.tag_ids = {}

    return self
end

function FallDamageToggle:_resolve_tags(warn)
    self.tag_ids = {}

    for i = 1, #self.tag_names do
        local tag_name = self.tag_names[i]
        local ok, tag_id = pcall(gettagid, TAG_CLASS, tag_name)
        if ok and tag_id and tag_id ~= 0 then
            self.tag_ids[tag_id] = tag_name
        elseif warn then
            hprintf(string.format(
                "[fall-damage-toggle] WARNING: could not resolve tag \"%s\" (class \"%s\") this round -- damage from it will NOT be blocked.",
                tostring(tag_name), TAG_CLASS
            ))
        end
    end
end

--- Call from the consuming script's OnScriptLoad. See WHY BOTH HOOKS in
--- the file header -- required alongside on_new_game, not optional.
function FallDamageToggle:on_script_load()
    -- Failures are silent -- the tag table may not be settled yet.
    self:_resolve_tags(false)

    if self.debug_log then
        hprintf(string.format(
            "[fall-damage-toggle] Loaded. deathplane_z=%s",
            self.deathplane_z ~= nil and tostring(self.deathplane_z) or "nil (blocking unconditionally)"
        ))
    end
end

--- Call from the consuming script's OnNewGame. See WHY BOTH HOOKS in the
--- file header -- required alongside on_script_load, not optional.
---@param map string
function FallDamageToggle:on_new_game(map)
    self:_resolve_tags(true)
end

--- Call from the consuming script's OnDamageApplication. false blocks
--- the hit; nil leaves it alone.
---@param receiver number
---@param causer number
---@param mapId number
---@param location number
---@param backtap boolean
---@return boolean|nil allow
function FallDamageToggle:on_damage_application(receiver, causer, mapId, location, backtap)
    local tag_name = self.tag_ids[mapId]
    if not tag_name then
        return
    end

    if self.deathplane_z ~= nil then
        local ok, _, _, z = pcall(getobjectcoords, receiver)
        if ok and z and z <= self.deathplane_z then
            if self.debug_log then
                hprintf(string.format(
                    "[fall-damage-toggle] allow deathplane receiver=0x%X tag=\"%s\" z=%.3f",
                    receiver, tag_name, z
                ))
            end
            return
        end
    end

    if self.debug_log then
        hprintf(string.format(
            "[fall-damage-toggle] block receiver=0x%X tag=\"%s\"",
            receiver, tag_name
        ))
    end

    return false
end

return FallDamageToggle
