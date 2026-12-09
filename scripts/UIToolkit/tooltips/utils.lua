---@omw-context player

local core = require('openmw.core')
local util = require('openmw.util')
local types = require('openmw.types')
local I = require('openmw.interfaces')
local Creature = types.Creature
local Item = types.Item
local Lockable = types.Lockable
local NPC = types.NPC

local context = require 'scripts.UIToolkit.scriptContext'
local isPlayer = context.get() == context.Types.Player

local l10n = core.l10n('UTKTooltips')
-- Unit strings for remaining durations are read from the engine's own l10n context,
-- the same DurationYear/.../DurationSecond keys MWGui::ToolTips::getDurationString formats
local l10nInterface = core.l10n('Interface')
local fEffectCostMult = core.getGMST('fEffectCostMult')
local sDefaultCellname = core.getGMST('sDefaultCellname')
local regionRecords = core.regions.records
local Utils = {}

function Utils.formatActiveEffectName(name, mgef, aef)
    local text = name
    if mgef.hasAttribute then
        local attribute = core.stats.Attribute.record(aef.affectedAttribute)
        text = text .. ' (' .. attribute.name .. ')'
    elseif mgef.hasSkill then
        local skill = core.stats.Skill.record(aef.affectedSkill)
        text = text .. ' (' .. skill.name .. ')'
    end
    return text
end

local magnitudeDisplayTypes =
{
    None = 'None',
    TimesInt = 'TimesInt',
    Feet = 'Feet',
    Level = 'Level',
    Percentage = 'Percentage',
    Points = 'Points',
}

-- To keep from going mad filling out this table
-- only fill out effects that DON'T return 'Points'
-- Leaving None to be determined by .hasMagnitude
local mgefMagnitudeDisplayType =
{
    -- Feet
    [core.magic.EFFECT_TYPE.DetectAnimal] = magnitudeDisplayTypes.Feet,
    [core.magic.EFFECT_TYPE.DetectEnchantment] = magnitudeDisplayTypes.Feet,
    [core.magic.EFFECT_TYPE.DetectKey] = magnitudeDisplayTypes.Feet,
    [core.magic.EFFECT_TYPE.Telekinesis] = magnitudeDisplayTypes.Feet,
    -- Level
    [core.magic.EFFECT_TYPE.CommandCreature] = magnitudeDisplayTypes.Level,
    [core.magic.EFFECT_TYPE.CommandHumanoid] = magnitudeDisplayTypes.Level,
    -- Times Int
    [core.magic.EFFECT_TYPE.FortifyMaximumMagicka] = magnitudeDisplayTypes.TimesInt,
    -- Percentage
    [core.magic.EFFECT_TYPE.Blind] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.Chameleon] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.Dispel] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.Reflect] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.ResistBlightDisease] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.ResistCommonDisease] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.ResistCorprusDisease] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.ResistFire] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.ResistFrost] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.ResistMagicka] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.ResistNormalWeapons] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.ResistParalysis] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.ResistPoison] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.ResistShock] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.WeaknessToBlightDisease] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.WeaknessToCommonDisease] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.WeaknessToCorprusDisease] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.WeaknessToFire] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.WeaknessToFrost] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.WeaknessToMagicka] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.WeaknessToNormalWeapons] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.WeaknessToPoison] = magnitudeDisplayTypes.Percentage,
    [core.magic.EFFECT_TYPE.WeaknessToShock] = magnitudeDisplayTypes.Percentage,
    -- None
    [core.magic.EFFECT_TYPE.Paralyze] = magnitudeDisplayTypes.None,
    [core.magic.EFFECT_TYPE.AlmsiviIntervention] = magnitudeDisplayTypes.None,
    [core.magic.EFFECT_TYPE.CureBlightDisease] = magnitudeDisplayTypes.None,
    [core.magic.EFFECT_TYPE.CureCommonDisease] = magnitudeDisplayTypes.None,
    [core.magic.EFFECT_TYPE.CureCorprusDisease] = magnitudeDisplayTypes.None,
    [core.magic.EFFECT_TYPE.CureParalyzation] = magnitudeDisplayTypes.None,
    [core.magic.EFFECT_TYPE.CurePoison] = magnitudeDisplayTypes.None,
    [core.magic.EFFECT_TYPE.Corprus] = magnitudeDisplayTypes.None,
    [core.magic.EFFECT_TYPE.DivineIntervention] = magnitudeDisplayTypes.None,
    [core.magic.EFFECT_TYPE.Paralyze] = magnitudeDisplayTypes.None,
    [core.magic.EFFECT_TYPE.Invisibility] = magnitudeDisplayTypes.None,
    [core.magic.EFFECT_TYPE.Mark] = magnitudeDisplayTypes.None,
    [core.magic.EFFECT_TYPE.Recall] = magnitudeDisplayTypes.None,
    [core.magic.EFFECT_TYPE.RemoveCurse] = magnitudeDisplayTypes.None,
    [core.magic.EFFECT_TYPE.Vampirism] = magnitudeDisplayTypes.None,
}

function Utils.getMagnitudeDisplayType(mgef)
    return mgefMagnitudeDisplayType[mgef.id] or magnitudeDisplayTypes.Points
end

function Utils.formatOneDecimal(n)
    -- Format with 1 decimal and then remove trailing .0
    return string.format("%.1f", n):gsub("%.0$", "")
end

---@param mgef openmw.core.MagicEffect
---@param plural boolean
function Utils.getMagicEffectUnits(mgef, plural)
    local displayType = mgefMagnitudeDisplayType[mgef.id]
    local unit = ''
    if displayType == magnitudeDisplayTypes.TimesInt then
        unit = l10n('XTimesINT')
    elseif displayType == magnitudeDisplayTypes.Percentage then
        unit = l10n('Percent')
    elseif displayType == magnitudeDisplayTypes.Feet then
        unit = l10n('Feet')
    elseif displayType == magnitudeDisplayTypes.Level then
        unit = plural and l10n('Levels') or l10n('Level')
    elseif displayType == nil or displayType == magnitudeDisplayTypes.Points then
        unit = plural and l10n('Points') or l10n('Point')
    end
    return unit
end

function Utils.formatMagnitude(mgef, magnitude)
    local displayType = Utils.getMagnitudeDisplayType(mgef)
    if displayType == magnitudeDisplayTypes.None or not magnitude then
        return ''
    end

    local text = ''
    magnitude = math.floor(magnitude)

    if displayType == magnitudeDisplayTypes.TimesInt then
        text = Utils.formatOneDecimal(magnitude / 10)
    else
        text = tostring(math.floor(magnitude))
        if displayType ~= magnitudeDisplayTypes.Percentage then
            text = text .. ' '
        end
    end

    local unit = Utils.getMagicEffectUnits(mgef, magnitude > 1)

    return text .. unit
end

function Utils.formatDuration(duration)
    duration = math.max(1, util.round(duration))
    local str = tostring(duration) .. ' '
    if duration == 1 then
        return str .. l10n('second')
    else
        return str .. l10n('seconds')
    end
end

--- Formats remaining duration the way the engine's tooltips do (MWGui::ToolTips::getDurationString):
--- at most two largest units, 30-day month and 365-day year, sub-second values render as 0 s.
--- The engine's unit strings already end in a space, so parts are concatenated without separators.
---@param duration number remaining seconds
---@return string
function Utils.formatRemainingDuration(duration)
    if duration < 1 then
        return l10nInterface('DurationSecond', { seconds = 0 })
    end
    local secondsPerMinute = 60
    local secondsPerHour = secondsPerMinute * 60
    local secondsPerDay = secondsPerHour * 24
    local secondsPerMonth = secondsPerDay * 30
    local secondsPerYear = secondsPerDay * 365
    local full = math.floor(duration)
    local years = math.floor(full / secondsPerYear)
    local months = math.floor(full % secondsPerYear / secondsPerMonth)
    local days = math.floor(full % secondsPerYear % secondsPerMonth / secondsPerDay)
    local hours = math.floor(full % secondsPerDay / secondsPerHour)
    local minutes = math.floor(full % secondsPerHour / secondsPerMinute)
    local seconds = full % secondsPerMinute
    local text = ''
    local units = 0
    if years > 0 then
        units = units + 1
        text = text .. l10nInterface('DurationYear', { years = years })
    end
    if months > 0 then
        units = units + 1
        text = text .. l10nInterface('DurationMonth', { months = months })
    end
    if units < 2 and days > 0 then
        units = units + 1
        text = text .. l10nInterface('DurationDay', { days = days })
    end
    if units < 2 and hours > 0 then
        units = units + 1
        text = text .. l10nInterface('DurationHour', { hours = hours })
    end
    if units >= 2 then
        return text
    end
    if minutes > 0 then
        text = text .. l10nInterface('DurationMinute', { minutes = minutes })
    end
    if seconds > 0 then
        text = text .. l10nInterface('DurationSecond', { seconds = seconds })
    end
    return text
end

function Utils.rangeString(range)
    if range == core.magic.RANGE.Self then
        return l10n('RangeSelf')
    elseif range == core.magic.RANGE.Target then
        return l10n('RangeTarget')
    elseif range == core.magic.RANGE.Touch then
        return l10n('RangeTouch')
    end
    print('Warning: Unexpected range: ' .. tostring(range))
end

function Utils.getAnyRecord(id)
    -- We do not have a convenient way to translate a record ID to a record without knowing its type.
    -- So iterate over all existing types until we find the right one
    for _, t in pairs(types) do
        if t.records then
            local record = t.records[id]
            if record then
                return record, t
            end
        end
    end
end

function Utils.getSkill(actor, skillId)
    if actor and NPC.objectIsInstance(actor) then
        return NPC.stats.skills[skillId](actor).modified
    elseif actor and Creature.objectIsInstance(actor) then
        local specialization = core.stats.Skill.record(skillId).specialization
        local creatureRecord = Creature.record(actor)
        return creatureRecord[specialization .. 'Skill']
    end
end

function Utils.getSoul(object)
    if object and Item.objectIsInstance(object) then
        local soul = Item.itemData(object).soul
        if soul then
            return Utils.getAnyRecord(soul)
        end
    end
end

function Utils.isTrapped(object)
    if object
        and Lockable.objectIsInstance(object)
        and Lockable.getTrapSpell(object) then
        return true
    end
end

--- Human-readable cell name, mirroring the engine's World::getCellName
---@param cell openmw.core.Cell
---@return string|nil nil only for a nameless interior cell
function Utils.cellDisplayName(cell)
    if cell.displayName ~= '' then
        return cell.displayName
    end
    if not cell.isExterior then
        return nil
    end
    if cell.region and cell.region ~= '' then
        local region = regionRecords[cell.region]
        if region and region.name ~= '' then
            return region.name
        end
        return cell.region
    end
    return sDefaultCellname
end

function Utils.soulGemValue(soulValue, baseValue, rebalanced)
    if not soulValue then return baseValue end
    if rebalanced then
        -- use the 'soul gem value rebalance' formula from the Morrowind Code Patch
        return 0.0001 * math.pow(soulValue, 3) + 2 * soulValue
    else
        return (baseValue or 0) * soulValue
    end
end

function Utils.maxEffectIndex(effects)
    local idx = 0
    for _, effect in pairs(effects) do
        -- effect.index is the c++ index, so we had to add 1
        idx = math.max(idx, effect.index + 1)
    end
    return idx
end

function Utils.unknownEffects(effects, max)
    local maxIndex = Utils.maxEffectIndex(effects)
    if max < maxIndex then
        local unknown = {}
        for i = max + 1, maxIndex do
            unknown[i] = true
        end
        return unknown
    end
end

if isPlayer then
    local camera = require('openmw.camera')
    function Utils.objectTooltipViewportCoords(object)
        local bb = object:getBoundingBox()
        if bb then
            local worldPos = bb.center + util.vector3(0, 0, bb.halfSize.z)
            local viewport = camera.worldToViewportVector(worldPos)
            return viewport
        end
    end
end

---@param items? UTKTooltips.RecipeItem[]
---@return UTKTooltips.RecipeItem?, integer
function Utils.findByName(items, name)
    if not items then return nil, 0 end
    for i = 1, #items do
        local item = items[i]
        if item.name == name then
            return item, i
        end
    end
    return nil, 0
end

local Armor = types.Armor
local armorTypeGmst = {
    [Armor.TYPE.Boots] = core.getGMST('iBootsWeight'),
    [Armor.TYPE.Cuirass] = core.getGMST('iCuirassWeight'),
    [Armor.TYPE.Greaves] = core.getGMST('iGreavesWeight'),
    [Armor.TYPE.Helmet] = core.getGMST('iHelmWeight'),
    [Armor.TYPE.LBracer] = core.getGMST('iGauntletWeight'),
    [Armor.TYPE.LGauntlet] = core.getGMST('iGauntletWeight'),
    [Armor.TYPE.LPauldron] = core.getGMST('iPauldronWeight'),
    [Armor.TYPE.RBracer] = core.getGMST('iGauntletWeight'),
    [Armor.TYPE.RGauntlet] = core.getGMST('iGauntletWeight'),
    [Armor.TYPE.RPauldron] = core.getGMST('iPauldronWeight'),
    [Armor.TYPE.Shield] = core.getGMST('iShieldWeight'),
}

local function asRecord(itemOrId)
    if not itemOrId then return end
    if type(itemOrId) == 'string' then
        return Armor.records[itemOrId]
    elseif itemOrId.__type.name == 'ESM::Armor' then
        return itemOrId
    end
    return Armor.records[itemOrId.recordId]
end

function Utils.getArmorSkill(itemOrId)
    local item = asRecord(itemOrId)
    if not item then
        return 'unarmored'
    end
    local weightGmst = armorTypeGmst[item.type]
    local epsilon = 0.0005
    if item.weight <= weightGmst * core.getGMST('fLightMaxMod') + epsilon then
        return 'lightarmor'
    elseif item.weight <= weightGmst * core.getGMST('fMedMaxMod') + epsilon then
        return 'mediumarmor'
    else
        return 'heavyarmor'
    end
end

---@param record openmw.types.ArmorRecord
---@param object openmw.Object?
---@return string
function Utils.armorWeightClass(record, object)
    local armorSkill
    if I.Combat.version >= 4 then
        ---@diagnostic disable-next-line: param-type-mismatch
        armorSkill = I.Combat.getArmorSkill(record)
    elseif object then
        armorSkill = I.Combat.getArmorSkill(object)
    else
        Utils.getArmorSkill(record)
    end
    assert(armorSkill)
    if armorSkill == 'lightarmor' then
        return l10n('Light')
    elseif armorSkill == 'mediumarmor' then
        return l10n('Medium')
    elseif armorSkill == 'heavyarmor' then
        return l10n('Heavy')
    end
    -- In case mods allow non-standard armor weight classes
    return core.stats.Skill.record(armorSkill).name
end

---@param spellRecord openmw.core.Spell
---@param actor openmw.Object
function Utils.getSpellEffectiveSchool(spellRecord, actor)
    local y = math.huge
    local effectiveSchool
    for i = 1, #spellRecord.effects do
        local effect = spellRecord.effects[i]
        local baseEffect = effect.effect
        local x = baseEffect.hasDuration and effect.duration or 1
        if not baseEffect.isAppliedOnce then
            x = math.max(x, 1)
        end
        x = x * 0.1 * baseEffect.baseCost
        x = x * 0.5 * (effect.magnitudeMin + effect.magnitudeMax)
        x = x + 0.05 * baseEffect.baseCost * effect.area
        if effect.range == core.magic.RANGE.Target then
            x = x * 1.5
        end
        x = x * core.getGMST('fEffectCostMult')

        local s = 2 * actor.type.stats.skills[baseEffect.school](actor).modified
        if (s - x) < y then
            y = s - x
            effectiveSchool = baseEffect.school
        end
    end
    return effectiveSchool
end

function Utils.getBaseSpellCost(spellId, isEnchant)
    local cost = 0

    local spellRecord
    if isEnchant then
        spellRecord = core.magic.enchantments.records[spellId]
    else
        spellRecord = core.magic.spells.records[spellId]
    end
    if not spellRecord then return cost end

    if not spellRecord.autocalcFlag then
        return spellRecord.cost
    end

    for _, effect in ipairs(spellRecord.effects) do
        local minMagnitude, maxMagnitude = 1, 1
        local baseEffect = effect.effect

        if baseEffect.hasMagnitude then
            minMagnitude = effect.magnitudeMin
            maxMagnitude = effect.magnitudeMax
        end
        if not isEnchant then
            minMagnitude = math.max(1, minMagnitude)
            maxMagnitude = math.max(1, maxMagnitude)
        end

        local x = baseEffect.hasDuration and effect.duration or 1
        if not baseEffect.isAppliedOnce then
            x = math.max(x, 1)
        end
        x = x * 0.1 * baseEffect.baseCost
        x = x * 0.5 * (effect.magnitudeMin + effect.magnitudeMax)
        x = x + 0.05 * baseEffect.baseCost * effect.area
        if effect.range == core.magic.RANGE.Target then
            x = x * 1.5
        end
        x = x * fEffectCostMult
        x = math.max(0, x)

        cost = cost + x
    end

    return cost
end

function Utils.getModifiedSpellCost(spellId, isEnchant, user, baseCost)
     baseCost = baseCost or Utils.getBaseSpellCost(spellId, isEnchant)

    local cost = math.floor(baseCost)

    if isEnchant and user and NPC.objectIsInstance(user) then
        local skill = user.type.stats.skills.enchant(user).modified
        local x = 0.01 * (110 - skill)
        cost = math.floor(x * cost)
        cost = math.max(cost, 1)
    end

    return cost
end

return Utils
