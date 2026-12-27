--[[ Spell Probe: casts configured abilities of a hero in base/scepter/shard/both modes.
     Supports per-ability/per-scenario step lists and Lua hooks for special setups. ]]

if CSpellProbe == nil then
    _G.CSpellProbe = class({})
end

local CONFIG = require("probe_config")
local HOOKS = {}
do
    local ok, h = pcall(require, "probe_hooks")
    if ok and type(h) == "table" then HOOKS = h end
end

local TARGET_DIST = 140
local ALLY_DIST = 100
local TREE_DIST = 120

local function default_steps(ability_id)
    return {
        { action = "cast", ability = ability_id },
        { action = "wait", time = 0.15 },
        { action = "snapshot", label = "s0" },
        { action = "wait", time = 0.20 },
        { action = "snapshot", label = "s1" },
        { action = "wait", time = 0.30 },
        { action = "snapshot", label = "s2" },
        { action = "wait", time = 0.50 },
        { action = "snapshot", label = "s3" },
    }
end

local function normalize_abilities(cfg)
    local out = {}
    for _, entry in ipairs(cfg.abilities or {}) do
        if type(entry) == "string" then
            out[#out + 1] = {
                id = entry,
                scenarios = { { name = "default", steps = default_steps(entry), cleanup = {} } },
            }
        elseif type(entry) == "table" then
            local id = entry.id or entry.ability
            local scenarios = {}
            if entry.scenarios and #entry.scenarios > 0 then
                for i, sc in ipairs(entry.scenarios) do
                    scenarios[#scenarios + 1] = {
                        name = sc.name or ("scenario" .. tostring(i)),
                        steps = sc.steps or default_steps(id),
                        cleanup = sc.cleanup or {},
                    }
                end
            else
                scenarios[1] = {
                    name = entry.name or "default",
                    steps = entry.steps or default_steps(id),
                    cleanup = entry.cleanup or {},
                }
            end
            out[#out + 1] = { id = id, modes = entry.modes, scenarios = scenarios }
        end
    end
    return out
end

local function enemy_team_of(hero)
    local t = hero and hero:GetTeam() or DOTA_TEAM_GOODGUYS
    if t == DOTA_TEAM_BADGUYS then return DOTA_TEAM_GOODGUYS end
    return DOTA_TEAM_BADGUYS
end

local function ally_team_of(hero)
    return hero and hero:GetTeam() or DOTA_TEAM_GOODGUYS
end

local function team_of(name, hero)
    if type(name) == "number" then return name end
    if name == "enemy" or name == "enemy2" or name == "dire" or name == "bad" then return enemy_team_of(hero) end
    if name == "ally" or name == "radiant" or name == "good" then return ally_team_of(hero) end
    if name == "neutral" then return DOTA_TEAM_NEUTRALS or 4 end
    if name == "hero" then return ally_team_of(hero) end
    return enemy_team_of(hero)
end

local function vec3(x, y, z)
    return Vector(x or 0, y or 0, z or 0)
end

local function vec_components(v)
    if v == nil then return nil end
    local ok, x, y, z = pcall(function()
        return v.x or v[1], v.y or v[2], v.z or v[3]
    end)
    if ok and x ~= nil then return tonumber(x) or 0, tonumber(y) or 0, tonumber(z) or 0 end
    return nil
end

local function is_vec(v)
    local x = vec_components(v)
    return x ~= nil
end

local function offset_vec(off)
    if not off then return vec3(0, 0, 0) end
    local x, y, z = vec_components(off)
    if x == nil then return vec3(0, 0, 0) end
    return vec3(x, y, z)
end

local function resolve_list(ctx, name)
    if name == nil then return {} end
    if type(name) ~= "string" then
        if type(name) == "table" and name.GetAbsOrigin == nil then return name end
        return { name }
    end
    if name == "hero" then return { ctx.hero } end
    if name == "enemy" then return ctx.enemy and { ctx.enemy } or {} end
    if name == "enemy2" then return ctx.enemy2 and { ctx.enemy2 } or {} end
    if name == "enemies" then
        local out = {}
        if ctx.enemy then out[#out + 1] = ctx.enemy end
        if ctx.enemy2 then out[#out + 1] = ctx.enemy2 end
        return out
    end
    if name == "ally" then return ctx.ally and { ctx.ally } or {} end
    if name == "tree" then return ctx.tree and { ctx.tree } or {} end
    local v = ctx.vars[name]
    if v == nil then return {} end
    if type(v) == "table" and v.GetAbsOrigin == nil then return v end
    return { v }
end

local function first_unit(ctx, name)
    local list = resolve_list(ctx, name)
    return list[1]
end

local function resolve_pos(ctx, spec, offset)
    local base
    if spec == nil then
        base = ctx.hero:GetAbsOrigin()
    elseif is_vec(spec) and (type(spec) ~= "table" or spec.GetAbsOrigin == nil) then
        local x, y, z = vec_components(spec)
        base = vec3(x, y, z)
    elseif type(spec) ~= "string" then
        if type(spec) == "table" and spec.GetAbsOrigin then base = spec:GetAbsOrigin()
        elseif type(spec) == "userdata" and spec.GetAbsOrigin then base = spec:GetAbsOrigin()
        else base = ctx.hero:GetAbsOrigin() end
    elseif spec == "hero" then
        base = ctx.hero:GetAbsOrigin()
    elseif spec == "enemy" and ctx.enemy then
        base = ctx.enemy:GetAbsOrigin()
    elseif spec == "ally" and ctx.ally then
        base = ctx.ally:GetAbsOrigin()
    elseif spec == "tree" and ctx.tree then
        base = ctx.tree:GetAbsOrigin()
    elseif spec == "forward" then
        base = ctx.hero:GetAbsOrigin() + Vector(TARGET_DIST, 0, 0)
    else
        local u = ctx.vars[spec]
        if type(u) == "table" and u.GetAbsOrigin == nil then u = u[1] end
        if u and u.GetAbsOrigin then base = u:GetAbsOrigin() else base = ctx.hero:GetAbsOrigin() end
    end
    return base + offset_vec(offset)
end

function CSpellProbe:Init()
    self.state = "waiting_for_game"
    self.wait = 0
    self.hero = nil
    self.enemy = nil
    self.ally = nil
    self.tree = nil
    self.target_positions = {}
    self.mode_index = 1
    self.ability_index = 1
    self.scenario_index = 1
    self.step_index = 1
    self.phase = "mode_start"
    self.wait_time = 0
    self.abilities = normalize_abilities(CONFIG)
    self.ctx = nil
    self.tracked_scenario_units = {}

    local GameMode = GameRules:GetGameModeEntity()
    GameMode:SetCustomGameForceHero(CONFIG.hero)
    GameRules:SetUseUniversalShopMode(true)
    GameRules:SetPreGameTime(0)
    GameRules:SetCustomGameSetupTimeout(0)
    GameRules:SetTimeOfDay(0.5)
    GameMode:SetDaynightCycleDisabled(true)
    GameMode:SetTowerBackdoorProtectionEnabled(true)
    GameMode:SetFixedRespawnTime(9999)
    GameMode:SetFogOfWarDisabled(true)
    GameMode:SetUnseenFogOfWarEnabled(false)
    GameMode:SetCameraDistanceOverride(1600)
    GameMode:SetCameraZRange(-500, 5000)
    Convars:SetBool("dota_all_vision", true)
    pcall(function() SendToServerConsole("host_timescale " .. tostring(CONFIG.timescale or 2)) end)
    pcall(function() Convars:SetFloat("host_timescale", CONFIG.timescale or 2) end)

    print("SPELL_PROBE|INIT|hero=" .. tostring(CONFIG.hero) .. "|abilities=" .. tostring(#self.abilities) .. "|timescale=" .. tostring(CONFIG.timescale or 2))
    GameMode:SetContextThink("SpellProbeThink", function() return self:OnThink() end, 0.05)
end

function Precache(context)
    PrecacheUnitByNameSync(CONFIG.hero, context)
    PrecacheUnitByNameSync("npc_dota_hero_axe", context)
end

function Activate()
    GameRules.spell_probe = CSpellProbe()
    GameRules.spell_probe:Init()
end

local function clear_scepter_shard(hero)
    for _, m in ipairs({ "modifier_item_ultimate_scepter_consumed", "modifier_item_ultimate_scepter", "modifier_item_aghanims_shard" }) do
        while hero:FindModifierByName(m) do
            hero:RemoveModifierByName(m)
        end
    end
    for _, item_name in ipairs({ "item_ultimate_scepter_2", "item_ultimate_scepter", "item_aghanims_shard" }) do
        local left = 10
        while left > 0 do
            local item = hero:FindItemInInventory(item_name)
            if not item then break end
            hero:RemoveItem(item)
            left = left - 1
        end
    end
end

local function grant_mode(hero, mode)
    clear_scepter_shard(hero)
    if mode == "scepter" or mode == "both" then
        hero:AddItemByName("item_ultimate_scepter_2")
    end
    if mode == "shard" or mode == "both" then
        hero:AddItemByName("item_aghanims_shard")
    end
end

local function reset_hero(hero, home)
    if hero.GetLevel and hero:GetLevel() < 30 then
        for _ = hero:GetLevel(), 29 do
            pcall(function() hero:HeroLevelUp(false) end)
        end
    end
    pcall(function() hero:Stop() end)
    if hero.SetForceAttackTarget then pcall(function() hero:SetForceAttackTarget(nil) end) end
    if home then pcall(function() hero:SetAbsOrigin(home) end) end
    -- clear all buffs/debuffs/modifiers from prior scenarios
    pcall(function() hero:Purge(true, true, true, true, false) end)
    hero:SetAbilityPoints(60)
    hero:SetHealth(hero:GetMaxHealth())
    hero:SetMana(hero:GetMaxMana())
    hero:SetIdleAcquire(false)
    hero:SetAcquisitionRange(0)
    local count = hero:GetAbilityCount()
    for i = 0, count - 1 do
        local ab = hero:GetAbilityByIndex(i)
        if ab then
            local max = ab:GetMaxLevel()
            if max and max > 0 then ab:SetLevel(max) end
            ab:EndCooldown()
        end
    end
end

local function setup_target_unit(u)
    if not u or u:IsNull() then return end
    if u.HeroLevelUp and u.GetLevel then
        local lvl = tonumber(u:GetLevel()) or 1
        while lvl < 30 do
            local ok = pcall(function() u:HeroLevelUp(false) end)
            if not ok then break end
            local nl = tonumber(u:GetLevel()) or lvl
            if nl <= lvl then break end
            lvl = nl
        end
    end
    pcall(function() u:SetBaseMaxHealth(100000) end)
    pcall(function() u:SetMaxHealth(100000) end)
    pcall(function() u:SetHealth(100000) end)
    pcall(function() u:SetMana(0) end)
    pcall(function() u:Hold() end)
    pcall(function() u:SetIdleAcquire(false) end)
    pcall(function() u:SetAcquisitionRange(0) end)
end

function CSpellProbe:DisableTowers()
    local towers = Entities:FindAllByClassname("npc_dota_tower")
    for _, t in pairs(towers) do
        t:SetAttackCapability(DOTA_UNIT_CAP_NO_ATTACK)
        t:SetAcquisitionRange(0)
        t:SetIdleAcquire(false)
        t:Hold()
        t:AddNoDraw()
    end
    print("SPELL_PROBE|TOWERS_DISABLED|" .. tostring(#towers))
end

function CSpellProbe:MakeTarget(key, offset, team_name)
    local pos = self.hero:GetAbsOrigin() + offset_vec(offset)
    local unit = CreateUnitByName("npc_dota_hero_axe", pos, true, nil, nil, team_of(team_name, self.hero))
    if unit then
        unit:SetControllableByAllPlayers(true)
        setup_target_unit(unit)
    end
    return unit, pos
end

function CSpellProbe:SpawnTargets()
    self.enemy, self.target_positions.enemy = self:MakeTarget("enemy", Vector(TARGET_DIST, 0, 0), "enemy")
    if self.enemy then print("SPELL_PROBE|TARGET_LEVEL|enemy|" .. tostring(self.enemy:GetLevel())) end
    self.enemy2, self.target_positions.enemy2 = self:MakeTarget("enemy2", Vector(TARGET_DIST, 60, 0), "enemy")
    self.ally, self.target_positions.ally = self:MakeTarget("ally", Vector(ALLY_DIST, 60, 0), "ally")
    for _, key in ipairs({ "enemy", "enemy2", "ally" }) do
        local pos = self.target_positions[key]
        if pos then
            print("SPELL_PROBE|TARGET|" .. key .. "|" .. tostring(pos.x) .. "," .. tostring(pos.y) .. "," .. tostring(pos.z))
        end
    end
end

function CSpellProbe:ResetTargets()
    local function reset_unit(key, unit_name, team_name)
        local pos = self.target_positions[key] or (self.hero:GetAbsOrigin() + Vector((key == "enemy" or key == "enemy2") and TARGET_DIST or ALLY_DIST, key == "enemy" and 0 or 60, 0))
        if not self[key] or self[key]:IsNull() or (self[key].IsAlive and not self[key]:IsAlive()) then
            local u = CreateUnitByName(unit_name, pos, true, nil, nil, team_of(team_name, self.hero))
            if u then
                u:SetControllableByAllPlayers(true)
                setup_target_unit(u)
            end
            self[key] = u
        else
            local u = self[key]
            pcall(function() u:Purge(true, true, true, true, false) end)
            pcall(function() u:SetAbsOrigin(pos) end)
            setup_target_unit(u)
        end
    end
    reset_unit("enemy", "npc_dota_hero_axe", "enemy")
    reset_unit("enemy2", "npc_dota_hero_axe", "enemy")
    reset_unit("ally", "npc_dota_hero_axe", "ally")
    if self.tree then
        pcall(function() self.tree:RemoveSelf() end)
        self.tree = nil
    end
end

function CSpellProbe:TrackUnit(ctx, unit)
    if not unit or unit:IsNull() then return end
    for _, u in ipairs(ctx.tracked) do
        if u == unit then return end
    end
    ctx.tracked[#ctx.tracked + 1] = unit
end

function CSpellProbe:ResolveAbility(ctx, name)
    if not name or name == "" then return ctx.ability end
    local ab = ctx.hero:FindAbilityByName(name)
    if not ab then
        print("SPELL_PROBE|ERROR|ability_not_found|" .. tostring(name))
    end
    return ab
end

function CSpellProbe:CastAbility(ctx, ability_name, step)
    local ab = self:ResolveAbility(ctx, ability_name)
    if not ab then return end
    local name = ab:GetAbilityName()
    local mode = ctx.mode
    local scenario = ctx.scenario
    print("SPELL_PROBE|CAST_BEGIN|" .. mode .. "|" .. scenario .. "|" .. name)
    if ab:IsPassive() then
        print("SPELL_PROBE|CAST_SKIP_PASSIVE|" .. mode .. "|" .. scenario .. "|" .. name)
        return
    end

    local behavior = ab:GetBehaviorInt()
    if bit.band(behavior, DOTA_ABILITY_BEHAVIOR_ATTACK) ~= 0 then
        local target = first_unit(ctx, "enemy")
        if step.target then target = first_unit(ctx, step.target) or target end
        local auto = ab.GetAutoCastState and ab:GetAutoCastState() or false
        if not auto and ab.ToggleAutoCast then pcall(function() ab:ToggleAutoCast() end) end
        if target then
            pcall(function() ctx.hero:CastAbilityOnTarget(target, ab, 0) end)
            pcall(function()
                if ctx.hero.SetIdleAcquire then ctx.hero:SetIdleAcquire(true) end
                if ctx.hero.SetAcquisitionRange then ctx.hero:SetAcquisitionRange(1200) end
                if ctx.hero.SetForceAttackTarget then ctx.hero:SetForceAttackTarget(target) end
            end)
        end
        print("SPELL_PROBE|CAST_INFO|" .. mode .. "|" .. scenario .. "|" .. name .. "|behavior=" .. tostring(behavior) .. "|attack_modifier=true|autocast=" .. tostring(ab.GetAutoCastState and ab:GetAutoCastState() or false))
        print("SPELL_PROBE|CAST_DONE|" .. mode .. "|" .. scenario .. "|" .. name)
        return
    end
    local target = first_unit(ctx, step.target)
    local target_pos = step.position and resolve_pos(ctx, step.position, step.offset) or nil
    local forced = step.mode
    local cast_kind = forced
    if not cast_kind then
        if target_pos then
            cast_kind = "point"
        elseif target then
            cast_kind = "unit"
        else
            cast_kind = "auto"
        end
    end

    if cast_kind == "auto" then
        local target_kind
        target, target_kind = self:PickTargetFor(ctx, ab)
        target_pos = target and target:GetAbsOrigin() or (ctx.hero:GetAbsOrigin() + Vector(TARGET_DIST, 0, 0))
        local is_toggle = bit.band(behavior, DOTA_ABILITY_BEHAVIOR_TOGGLE) ~= 0
        local is_unit = bit.band(behavior, DOTA_ABILITY_BEHAVIOR_UNIT_TARGET) ~= 0 or bit.band(behavior, DOTA_ABILITY_BEHAVIOR_OPTIONAL_UNIT_TARGET) ~= 0
        local is_point = bit.band(behavior, DOTA_ABILITY_BEHAVIOR_POINT) ~= 0 or bit.band(behavior, DOTA_ABILITY_BEHAVIOR_OPTIONAL_POINT) ~= 0
        local is_dir = bit.band(behavior, DOTA_ABILITY_BEHAVIOR_DIRECTIONAL) ~= 0
        local is_vector = bit.band(behavior, DOTA_ABILITY_BEHAVIOR_VECTOR_TARGETING) ~= 0
        local is_last_resort_point = bit.band(behavior, DOTA_ABILITY_BEHAVIOR_LAST_RESORT_POINT) ~= 0
        print("SPELL_PROBE|CAST_INFO|" .. mode .. "|" .. scenario .. "|" .. name .. "|behavior=" .. tostring(behavior)
            .. "|target=" .. tostring(target_kind) .. "|toggle=" .. tostring(is_toggle)
            .. "|unit=" .. tostring(is_unit) .. "|point=" .. tostring(is_point)
            .. "|dir=" .. tostring(is_dir) .. "|vector=" .. tostring(is_vector)
            .. "|last_point=" .. tostring(is_last_resort_point))
        if is_toggle then
            cast_kind = "toggle"
        elseif is_unit and not is_point and target then
            cast_kind = "unit"
        elseif is_point or is_dir or is_vector or is_last_resort_point then
            cast_kind = "point"
        elseif is_unit and target then
            cast_kind = "unit"
        else
            cast_kind = "no_target"
        end
    end

    if step.alt_cast ~= nil and ab.SetAltCastState then
        pcall(function() ab:SetAltCastState(step.alt_cast == true) end)
    end

    local ok, err = pcall(function()
        if cast_kind == "toggle" or cast_kind == "toggle_off" then
            ctx.hero:CastAbilityToggle(ab, 0)
        elseif cast_kind == "unit" then
            if not target then target = first_unit(ctx, "enemy") end
            if target then
                ctx.hero:CastAbilityOnTarget(target, ab, 0)
            else
                ctx.hero:CastAbilityNoTarget(ab, 0)
            end
        elseif cast_kind == "point" then
            if not target_pos then target_pos = resolve_pos(ctx, "enemy", step.offset) end
            ctx.hero:CastAbilityOnPosition(target_pos, ab, 0)
        elseif cast_kind == "immediate" then
            ctx.hero:CastAbilityImmediately(ab, 0)
        else
            ctx.hero:CastAbilityNoTarget(ab, 0)
        end
    end)
    if not ok then
        print("SPELL_PROBE|CAST_ERROR|" .. mode .. "|" .. scenario .. "|" .. name .. "|" .. tostring(err))
    else
        print("SPELL_PROBE|CAST_DONE|" .. mode .. "|" .. scenario .. "|" .. name)
    end
end

function CSpellProbe:PickTargetFor(ctx, ability)
    local team = ability:GetAbilityTargetTeam()
    local ttype = ability:GetAbilityTargetType()
    local teammate = bit.band(team, DOTA_UNIT_TARGET_TEAM_FRIENDLY) ~= 0
    local teamenemy = bit.band(team, DOTA_UNIT_TARGET_TEAM_ENEMY) ~= 0
    local want_tree = bit.band(ttype, DOTA_UNIT_TARGET_TREE) ~= 0
    if want_tree and ctx.tree then return ctx.tree, "tree" end
    if teammate and not teamenemy and ctx.ally then return ctx.ally, "ally" end
    if ctx.enemy then return ctx.enemy, "enemy" end
    return ctx.ally, "ally"
end

function CSpellProbe:ExecuteStep(ctx, step, is_cleanup)
    local action = step.action
    if action == "wait" then
        return tonumber(step.time or step.seconds or 1) or 1
    elseif action == "snapshot" then
        local label = step.label or "snap"
        print("SPELL_PROBE|SNAPSHOT|" .. ctx.mode .. "|" .. ctx.ability_name .. "|" .. ctx.scenario .. "|" .. label)
        return CONFIG.snapshot_wait or 0.2
    elseif action == "marker" then
        print("SPELL_PROBE|MARK|" .. ctx.mode .. "|" .. ctx.ability_name .. "|" .. ctx.scenario .. "|" .. tostring(step.label or ""))
        return 0
    elseif action == "cast" then
        self:CastAbility(ctx, step.ability or ctx.ability_name, step)
        return 0
    elseif action == "spawn" then
        local pos = resolve_pos(ctx, step.near or "hero", step.offset)
        local u = CreateUnitByName(step.unit or "npc_dota_hero_axe", pos, true, nil, nil, team_of(step.team or "enemy", ctx.hero))
        if u then
            if step.health then
                u:SetMaxHealth(step.health)
                u:SetHealth(step.health)
            end
            if step.controllable ~= false then u:SetControllableByAllPlayers(true) end
            if step.hold ~= false then u:Hold() end
            u:SetIdleAcquire(false)
            u:SetAcquisitionRange(0)
            if step.no_draw then u:AddNoDraw() end
            if step.key then ctx.vars[step.key] = u end
            if step.track ~= false then self:TrackUnit(ctx, u) end
        end
        return 0
    elseif action == "spawn_tree" then
        local pos = resolve_pos(ctx, step.near or "enemy", step.offset)
        local t = CreateTempTree(pos, tonumber(step.duration or 120) or 120)
        if t then
            if step.key then ctx.vars[step.key] = t end
            if step.key == "tree" then ctx.tree = t end
            if step.track ~= false then self:TrackUnit(ctx, t) end
        end
        return 0
    elseif action == "find_units" then
        local pos = resolve_pos(ctx, step.near or "hero", step.offset)
        local team_name = step.team or "friendly"
        local team_filter = DOTA_UNIT_TARGET_TEAM_FRIENDLY
        if team_name == "enemy" then team_filter = DOTA_UNIT_TARGET_TEAM_ENEMY
        elseif team_name == "both" or team_name == "all" then team_filter = DOTA_UNIT_TARGET_TEAM_BOTH end
        local flags = bit.bor(
            DOTA_UNIT_TARGET_FLAG_INVULNERABLE or 0,
            DOTA_UNIT_TARGET_FLAG_OUT_OF_WORLD or 0,
            DOTA_UNIT_TARGET_FLAG_MAGIC_IMMUNE_ENEMIES or 0
        )
        local radius = tonumber(step.radius or 1200) or 1200
        local found = FindUnitsInRadius(ctx.hero:GetTeam(), pos, nil, radius, team_filter, DOTA_UNIT_TARGET_ALL, flags, FIND_CLOSEST, false)
        local result = {}
        local want_name = step.name and string.lower(step.name) or nil
        local exclude = step.exclude_existing ~= false
        local want_owner = step.owner == "hero" and ctx.hero or nil
        for _, u in ipairs(found) do
            local skip = false
            if exclude and (u == ctx.hero or u == ctx.enemy or u == ctx.enemy2 or u == ctx.ally) then skip = true end
            if not skip and want_name and not string.find(string.lower(u:GetUnitName()), want_name, 1, true) then skip = true end
            if not skip and want_owner and u:GetOwner() ~= want_owner then skip = true end
            if not skip then
                result[#result + 1] = u
                if step.track ~= false then self:TrackUnit(ctx, u) end
                if step.take ~= false and step.exclude_existing ~= false and (u == ctx.hero or u == ctx.enemy or u == ctx.enemy2 or u == ctx.ally) == false then
                    -- keep found summons in tracked so they do not leak into the next scenario
                end
            end
        end
        if step.key then ctx.vars[step.key] = result end
        return 0
    elseif action == "order" then
        local actors = resolve_list(ctx, step.actor or "hero")
        local target = first_unit(ctx, step.target)
        local pos = step.position and resolve_pos(ctx, step.position, step.offset) or nil
        local kind = step.kind or "attack"
        for _, actor in ipairs(actors) do
            if actor and not actor:IsNull() then
                local ok, err = pcall(function()
                    if kind == "attack" then
                        if actor.SetIdleAcquire then actor:SetIdleAcquire(true) end
                        if actor.SetAcquisitionRange then actor:SetAcquisitionRange(1200) end
                        if actor.SetForceAttackTarget and target then actor:SetForceAttackTarget(target) end
                    elseif kind == "move" then
                        actor:MoveToPosition(pos or (target and target:GetAbsOrigin()) or ctx.hero:GetAbsOrigin())
                    elseif kind == "move_to" and target then
                        if actor.MoveToTargetToAttack then actor:MoveToTargetToAttack(target) end
                    elseif kind == "stop" then
                        actor:Stop()
                    elseif kind == "hold" then
                        if actor.Hold then actor:Hold() end
                    end
                end)
                if not ok then print("SPELL_PROBE|ORDER_ERROR|" .. tostring(kind) .. "|" .. tostring(err)) end
            end
        end
        return 0
    elseif action == "set" then
        local units = resolve_list(ctx, step.target or "hero")
        for _, u in ipairs(units) do
            if u and not u:IsNull() then
                if step.health then u:SetHealth(step.health) end
                if step.max_health then u:SetMaxHealth(step.max_health) end
                if step.mana then u:SetMana(step.mana) end
                if step.owner then
                    local owners = resolve_list(ctx, step.owner)
                    if owners[1] then pcall(function() u:SetOwner(owners[1]) end) end
                end
                if step.name then u:SetUnitName(step.name) end
            end
        end
        return 0
    elseif action == "remove" then
        local units = resolve_list(ctx, step.target)
        for _, u in ipairs(units) do
            if u and not u:IsNull() then
                pcall(function() u:ForceKill(false) end)
                pcall(function() u:RemoveSelf() end)
            end
        end
        return 0
    elseif action == "console" then
        if step.command then SendToServerConsole(step.command) end
        return 0
    elseif action == "add_ability" then
        if step.ability then
            local ab = ctx.hero:AddAbility(step.ability)
            if ab then
                ab:SetLevel(step.level or ab:GetMaxLevel())
                if step.key then ctx.vars[step.key] = ab end
            end
        end
        return 0
    elseif action == "hook" then
        local fn = HOOKS[step.name or step.hook]
        if not fn then
            print("SPELL_PROBE|ERROR|missing_hook|" .. tostring(step.name or step.hook))
        else
            local ok, err = pcall(fn, ctx, step.args or step)
            if not ok then print("SPELL_PROBE|ERROR|hook|" .. tostring(step.name) .. "|" .. tostring(err)) end
        end
        return 0
    else
        print("SPELL_PROBE|ERROR|unknown_action|" .. tostring(action))
        return 0
    end
end

-- The state machine below is used instead of RunScenario above; kept simple and synchronous per 0.05 think.

function CSpellProbe:MakeCtx(mode, ability_name, ability, scenario)
    local ctx = {
        hero = self.hero,
        enemy = self.enemy,
        enemy2 = self.enemy2,
        ally = self.ally,
        tree = self.tree,
        targets = { enemy = self.enemy, enemy2 = self.enemy2, ally = self.ally, tree = self.tree },
        vars = {},
        tracked = {},
        mode = mode,
        ability_name = ability_name,
        ability = ability,
        scenario = scenario,
    }
    ctx.track = function(unit) self:TrackUnit(ctx, unit) end
    return ctx
end

function CSpellProbe:CleanupScenario(ctx)
    for i = #ctx.tracked, 1, -1 do
        local u = ctx.tracked[i]
        if u and not u:IsNull() then
            pcall(function() u:ForceKill(false) end)
            pcall(function() u:RemoveSelf() end)
        end
    end
    ctx.tracked = {}
end

function CSpellProbe:OnThink()
    local state = GameRules:State_Get()
    if state >= DOTA_GAMERULES_STATE_POST_GAME then return nil end

    if self.state == "waiting_for_game" then
        if state ~= DOTA_GAMERULES_STATE_GAME_IN_PROGRESS then return 0.25 end
        self.wait = self.wait + 0.25
        local hero = PlayerResource:GetSelectedHeroEntity(0)
        if not hero then
            local player = PlayerResource:GetPlayer(0)
            if player and self.wait >= 2.0 then hero = CreateHeroForPlayer(CONFIG.hero, player) end
        end
        if hero then
            self.hero = hero
            self.state = "setup"
            self.wait = 0
            print("SPELL_PROBE|HERO|" .. tostring(hero:GetUnitName()))
        elseif self.wait > 20 then
            print("SPELL_PROBE|ERROR|no hero spawned")
            self.state = "done"
        end
        return 0.25
    end

    if self.state == "setup" then
        self.wait = self.wait + 0.25
        if self.wait < 1.0 then return 0.25 end
        self.hero_home = self.hero:GetAbsOrigin()
        reset_hero(self.hero, self.hero_home)
        self:DisableTowers()
        self:SpawnTargets()
        self.hero:SetMana(self.hero:GetMaxMana())
        self.hero:SetHealth(self.hero:GetMaxHealth())
        local player = PlayerResource:GetPlayer(0)
        if player and player.SetAssignedHeroEntity then pcall(function() player:SetAssignedHeroEntity(self.hero) end) end
        pcall(function() PlayerResource:SetOverrideSelectionEntity(0, self.hero) end)
        pcall(function() PlayerResource:SetCameraTarget(0, self.hero) end)
        pcall(function() GameRules:CenterCameraOnUnit(0, self.hero) end)
        pcall(function() Convars:SetBool("dota_all_vision", true) end)
        self.state = "running"
        self.mode_index = 1
        self.phase = "mode_start"
        print("SPELL_PROBE|READY")
        return 0.25
    end

    if self.state == "running" then
        self:Step()
        return 0.05
    end
    return nil
end

function CSpellProbe:Step()
    if self.phase == "mode_start" then
        if self.mode_index > #(CONFIG.modes or { "base" }) then
            print("SPELL_PROBE|ALL_DONE")
            self.state = "done"
            return
        end
        self.current_mode = CONFIG.modes[self.mode_index]
        reset_hero(self.hero, self.hero_home)
        grant_mode(self.hero, self.current_mode)
        local has_scepter = self.hero:FindModifierByName("modifier_item_ultimate_scepter_consumed") ~= nil
        local has_shard = self.hero:FindModifierByName("modifier_item_aghanims_shard") ~= nil
        print("SPELL_PROBE|MODE_BEGIN|" .. self.current_mode .. "|scepter=" .. tostring(has_scepter) .. "|shard=" .. tostring(has_shard))
        self.ability_index = 1
        self.phase = "ability_start"
        return
    end

    if self.phase == "ability_start" then
        if self.ability_index > #self.abilities then
            self.mode_index = self.mode_index + 1
            self.phase = "mode_start"
            return
        end
        self.current_entry = self.abilities[self.ability_index]
        local allowed = true
        if self.current_entry.modes then
            allowed = false
            for _, m in ipairs(self.current_entry.modes) do
                if m == self.current_mode then allowed = true break end
            end
        end
        if not allowed then
            self.ability_index = self.ability_index + 1
            return
        end
        self.scenario_index = 1
        self.phase = "scenario_start"
        return
    end

    if self.phase == "scenario_start" then
        local entry = self.current_entry
        if self.scenario_index > #entry.scenarios then
            self.ability_index = self.ability_index + 1
            self.phase = "ability_start"
            return
        end
        self.current_scenario = entry.scenarios[self.scenario_index]
        self.current_ability_name = entry.id
        self.current_ability = (entry.id ~= "__attack__") and self.hero:FindAbilityByName(entry.id) or nil
        reset_hero(self.hero, self.hero_home)
        grant_mode(self.hero, self.current_mode)
        self:ResetTargets()
        self.ctx = self:MakeCtx(self.current_mode, entry.id, self.current_ability, self.current_scenario.name)
        self.ctx.enemy = self.enemy
        self.ctx.enemy2 = self.enemy2
        self.ctx.ally = self.ally
        self.ctx.tree = self.tree
        self.ctx.targets = { enemy = self.enemy, enemy2 = self.enemy2, ally = self.ally, tree = self.tree }
        if entry.id == "__attack__" then
            -- pseudo-ability for the hero's normal attack scenario
        elseif not self.current_ability then
            print("SPELL_PROBE|MISSING_ABILITY|" .. self.current_mode .. "|" .. entry.id)
            self.ability_index = self.ability_index + 1
            self.phase = "ability_start"
            return
        elseif self.current_ability:IsPassive() or (self.current_ability:IsHidden() and not entry.allow_hidden) then
            print("SPELL_PROBE|SKIP_ABILITY|" .. self.current_mode .. "|" .. entry.id
                .. "|passive=" .. tostring(self.current_ability:IsPassive())
                .. "|hidden=" .. tostring(self.current_ability:IsHidden()))
            self.ability_index = self.ability_index + 1
            self.phase = "ability_start"
            return
        else
            local max = self.current_ability:GetMaxLevel()
            if max and max > 0 then self.current_ability:SetLevel(max) end
            self.current_ability:EndCooldown()
            print("SPELL_PROBE|ABILITY_INFO|" .. self.current_mode .. "|" .. entry.id .. "|scenario=" .. self.current_scenario.name
                .. "|hidden=" .. tostring(self.current_ability:IsHidden())
                .. "|passive=" .. tostring(self.current_ability:IsPassive())
                .. "|level=" .. tostring(self.current_ability:GetLevel())
                .. "|max=" .. tostring(self.current_ability:GetMaxLevel()))
        end
        self.step_index = 1
        self.phase = "scenario_wait"
        self.wait_time = CONFIG.start_wait or 0.35
        print("SPELL_PROBE|SCENARIO_BEGIN|" .. self.current_mode .. "|" .. entry.id .. "|" .. self.current_scenario.name)
        return
    end

    if self.phase == "scenario_wait" then
        self.wait_time = self.wait_time - 0.05
        if self.wait_time > 0 then return end
        self.phase = "steps"
        return
    end

    if self.phase == "steps" then
        local steps = self.current_scenario.steps or {}
        if self.step_index > #steps then
            self.step_index = 1
            self.phase = "cleanup"
            return
        end
        local step = steps[self.step_index]
        local delay = self:ExecuteStep(self.ctx, step, false) or 0
        if delay > 0 then
            self.wait_time = delay
            self.phase = "step_wait"
        else
            self.step_index = self.step_index + 1
        end
        return
    end

    if self.phase == "step_wait" then
        self.wait_time = self.wait_time - 0.05
        if self.wait_time > 0 then return end
        self.step_index = self.step_index + 1
        self.phase = "steps"
        return
    end

    if self.phase == "cleanup" then
        local cleanup = self.current_scenario.cleanup or {}
        if self.step_index <= #cleanup then
            local step = cleanup[self.step_index]
            local delay = self:ExecuteStep(self.ctx, step, true) or 0
            if delay > 0 then
                self.wait_time = delay
                self.phase = "cleanup_wait"
            else
                self.step_index = self.step_index + 1
            end
            return
        end
        if self.current_ability and self.current_ability.GetAutoCastState and self.current_ability:GetAutoCastState() then
            pcall(function() self.current_ability:ToggleAutoCast() end)
        end
        if self.current_ability and self.current_ability.GetToggleState and self.current_ability:GetToggleState() then
            pcall(function() self.hero:CastAbilityToggle(self.current_ability, 0) end)
        end
        if self.current_ability and self.current_ability.IsChanneling and self.current_ability:IsChanneling() then
            pcall(function() self.current_ability:EndChannel(true) end)
        end
        if self.hero and self.hero.SetForceAttackTarget then pcall(function() self.hero:SetForceAttackTarget(nil) end) end
        self:CleanupScenario(self.ctx)
        reset_hero(self.hero, self.hero_home)
        self.scenario_index = self.scenario_index + 1
        self.phase = "scenario_start"
        return
    end

    if self.phase == "cleanup_wait" then
        self.wait_time = self.wait_time - 0.05
        if self.wait_time > 0 then return end
        self.step_index = self.step_index + 1
        self.phase = "cleanup"
        return
    end
end
