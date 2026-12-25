-- DPS Ghost (WoW Forever)
-- Race your own best damage on each boss, like a ghost car in a racing game.
--
-- How it works with WoW Forever's addon rules:
--  * During combat your damage is a "secret value": the addon may pass it to
--    a status bar (the game draws it) but may not read or compare it.
--  * The ghost bar is your saved best, so the addon can move it freely.
--  * After combat the numbers are readable again, so the verdict (and saving
--    a new best) happens then.

local ADDON_NAME = "DpsGhost"
local MIN_FIGHT = 5   -- seconds; shorter kills are not recorded
local HISTORY = 10    -- runs kept per boss

local IsSecret = issecretvalue or function() return false end
local DM = C_DamageMeter
local SESSION_CURRENT = (Enum and Enum.DamageMeterSessionType and Enum.DamageMeterSessionType.Current) or 1
local TYPE_DAMAGE = (Enum and Enum.DamageMeterType and Enum.DamageMeterType.DamageDone) or 0

local DEFAULTS = {
    enabled = true,
    sound = true,
    results = true,   -- show the results panel after a fight
    share = true,     -- send your best runs to your guild and group
}

local ICON = "Interface\\Icons\\Ability_Rogue_Sprint"

local db, diag

------------------------------------------------------------------------
-- Helpers
------------------------------------------------------------------------

local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cffb48cffDPS Ghost:|r " .. msg)
end

local function Diag(key, value)
    if diag then diag[key] = value end
end

local function DiagError(msg)
    if not diag then return end
    diag.errors = diag.errors or {}
    if #diag.errors < 10 then table.insert(diag.errors, date("%H:%M:%S") .. " " .. tostring(msg)) end
end

local function Short(n)
    if n >= 1e6 then return string.format("%.2fM", n / 1e6) end
    if n >= 1e4 then return string.format("%.1fk", n / 1e3) end
    return string.format("%d", n)
end

local function Clock(sec)
    sec = math.floor(sec + 0.5)
    return string.format("%d:%02d", math.floor(sec / 60), sec % 60)
end

local function SpecID()
    if GetSpecialization then
        local ok, s = pcall(GetSpecialization)
        if ok and s and not IsSecret(s) then return s end
    end
    return 0
end

------------------------------------------------------------------------
-- Damage meter access
------------------------------------------------------------------------

local function GetSession(sessionType)
    if not (DM and DM.GetCombatSessionFromType) then return nil end
    local ok, s = pcall(DM.GetCombatSessionFromType, sessionType, TYPE_DAMAGE)
    if ok then return s end
    DiagError("GetCombatSessionFromType: " .. tostring(s))
end

-- Your own entry in a session. isLocalPlayer is never hidden.
local function MySource(session)
    if type(session) ~= "table" or type(session.combatSources) ~= "table" then return nil end
    for _, src in ipairs(session.combatSources) do
        if src.isLocalPlayer then return src end
    end
end

-- After combat: your total damage and the fight length, if readable
local function ReadFinishedFight()
    local session = GetSession(SESSION_CURRENT)
    local src = MySource(session)
    local total = src and src.totalAmount
    local dur = session and session.durationSeconds
    if total ~= nil and not IsSecret(total) and total > 0 then
        if dur ~= nil and IsSecret(dur) then dur = nil end
        return total, dur, "current"
    end
    -- Fallback: the newest finished session in the list
    if DM and DM.GetAvailableCombatSessions and DM.GetCombatSessionFromID then
        local ok, list = pcall(DM.GetAvailableCombatSessions)
        if ok and type(list) == "table" and #list > 0 then
            local last = list[#list]
            local ok2, s2 = pcall(DM.GetCombatSessionFromID, last.sessionID, TYPE_DAMAGE)
            if ok2 then
                local src2 = MySource(s2)
                local t2 = src2 and src2.totalAmount
                local d2 = s2 and s2.durationSeconds
                if t2 ~= nil and not IsSecret(t2) and t2 > 0 then
                    if d2 ~= nil and IsSecret(d2) then d2 = nil end
                    return t2, d2, "list"
                end
            end
        end
    end
    return nil
end

-- When other mobs kept you in combat after the boss died, "current" may be
-- the leftover mobs or the whole pull. Look through the meter's recorded
-- fights for the one that is just the boss: same length as the encounter.
local BossSession = {}

-- ID of the newest recorded fight, noted when the boss is pulled
function BossSession.LastID()
    if not (DM and DM.GetAvailableCombatSessions) then return nil end
    local ok, list = pcall(DM.GetAvailableCombatSessions)
    local last = ok and type(list) == "table" and list[#list]
    local id = last and last.sessionID
    if id == nil or IsSecret(id) then return nil end
    return id
end

-- Returns your total and the session ID, or nil if no fight matches
function BossSession.Find(f, encounterDur)
    if not (DM and DM.GetAvailableCombatSessions and DM.GetCombatSessionFromID) then return nil end
    local ok, list = pcall(DM.GetAvailableCombatSessions)
    if not ok or type(list) ~= "table" then return nil end
    local seen, bestTotal, bestID, bestScore = {}, nil, nil, nil
    for i = math.max(1, #list - 9), #list do
        local id, name = list[i].sessionID, list[i].name
        if id ~= nil and not IsSecret(id) and (not f.lastSession or id >= f.lastSession) then
            local ok2, s = pcall(DM.GetCombatSessionFromID, id, TYPE_DAMAGE)
            local src = ok2 and MySource(s) or nil
            local total = src and src.totalAmount
            local dur = ok2 and type(s) == "table" and s.durationSeconds or nil
            if dur == nil or IsSecret(dur) then dur = list[i].durationSeconds end
            if dur ~= nil and IsSecret(dur) then dur = nil end
            if name ~= nil and IsSecret(name) then name = nil end
            table.insert(seen, string.format("%s=%s", tostring(name), dur and string.format("%.0fs", dur) or "?"))
            if total ~= nil and not IsSecret(total) and total > 0 and dur
                and dur <= encounterDur + 4 and dur >= encounterDur * 0.8 - 2 then
                -- Closest length wins; the boss's name on it settles it
                local named = type(name) == "string" and name:find(f.label, 1, true)
                local score = math.abs(dur - encounterDur) - (named and 1000 or 0)
                if not bestScore or score < bestScore then
                    bestTotal, bestID, bestScore = total, id, score
                end
            end
        end
    end
    Diag("lateFight", string.format("%s: %.0fs encounter, sessions %s", f.label, encounterDur, table.concat(seen, ", ")))
    return bestTotal, bestID
end

-- Field names of a table, for diagnostics when the meter answers in an
-- unexpected shape
local function KeysOf(t)
    if type(t) ~= "table" then return type(t) end
    local keys = {}
    for k in pairs(t) do table.insert(keys, tostring(k)) end
    table.sort(keys)
    return table.concat(keys, ",")
end

-- Your damage broken down by spell for the fight that just ended, like a
-- damage meter's spell view. Read after combat, when the values are no
-- longer hidden. Returns { {id, amt, pet}, ... } biggest first, or nil.
local SPELLS_KEPT = 20
local function ReadSpells(sessionID)
    if not DM then Diag("spells", "no damage meter") return nil end
    local guid = UnitGUID("player")
    local src, from
    if sessionID then
        -- One particular recorded fight; never mix in another one's spells
        if not DM.GetCombatSessionSourceFromID then return nil end
        local ok, s = pcall(DM.GetCombatSessionSourceFromID, sessionID, TYPE_DAMAGE, guid)
        if not ok or type(s) ~= "table" then return nil end
        src, from = s, "boss session"
    elseif DM.GetCombatSessionSourceFromType then
        local ok, s = pcall(DM.GetCombatSessionSourceFromType, SESSION_CURRENT, TYPE_DAMAGE, guid)
        if ok and type(s) == "table" then src, from = s, "type" else DiagError("SourceFromType: " .. tostring(s)) end
    end
    if not src and DM.GetCombatSessionSourceFromID and DM.GetAvailableCombatSessions then
        local ok, list = pcall(DM.GetAvailableCombatSessions)
        if ok and type(list) == "table" and #list > 0 then
            local ok2, s = pcall(DM.GetCombatSessionSourceFromID, list[#list].sessionID, TYPE_DAMAGE, guid)
            if ok2 and type(s) == "table" then src, from = s, "id" else DiagError("SourceFromID: " .. tostring(s)) end
        end
    end
    if not src then
        -- Some versions may put the spells on the session's own entry
        local mine = MySource(GetSession(SESSION_CURRENT))
        if mine and type(mine.combatSpells) == "table" then src, from = mine, "session" end
    end
    local spells = src and (src.combatSpells or src.spells)
    if type(spells) ~= "table" then
        Diag("spells", "no spell list; source fields: " .. KeysOf(src))
        return nil
    end
    Diag("spellFields", KeysOf(spells[1]))

    -- Merge repeats of the same spell (same pet), then biggest first
    local byKey, out, hidden = {}, {}, 0
    for _, sp in ipairs(spells) do
        local id, amt, pet = sp.spellID, sp.totalAmount, sp.creatureName
        if IsSecret(id) or IsSecret(amt) then
            hidden = hidden + 1
        elseif id and type(amt) == "number" and amt > 0 then
            if IsSecret(pet) or type(pet) ~= "string" or pet == "" or pet == UnitName("player") then pet = nil end
            local key = tostring(id) .. ":" .. (pet or "")
            local e = byKey[key]
            if e then
                e.amt = e.amt + amt
            else
                e = { id = id, amt = amt, pet = pet }
                byKey[key] = e
                table.insert(out, e)
            end
        end
    end
    table.sort(out, function(a, b) return a.amt > b.amt end)
    while #out > SPELLS_KEPT do table.remove(out) end
    Diag("spells", string.format("%d spells from %s (%d listed, %d hidden)", #out, from, #spells, hidden))
    return #out > 0 and out or nil
end

------------------------------------------------------------------------
-- Race frame: ghost bar (your best) above your live bar
------------------------------------------------------------------------

local race = CreateFrame("Frame", "DpsGhostRaceFrame", UIParent, "BackdropTemplate")
race:SetSize(300, 112)
race:SetPoint("CENTER", UIParent, "CENTER", 0, -180)
race:SetMovable(true)
race:SetClampedToScreen(true)
race:RegisterForDrag("LeftButton")
race:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8" })
race:SetBackdropColor(0, 0, 0, 0.55)
race:Hide()

race.title = race:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
race.title:SetPoint("TOPLEFT", 8, -6)
race.timer = race:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
race.timer:SetPoint("TOPRIGHT", -8, -6)

local function MakeBar(y, r, g, b, a)
    local bar = CreateFrame("StatusBar", nil, race)
    bar:SetPoint("TOPLEFT", race, "TOPLEFT", 8, y)
    bar:SetPoint("TOPRIGHT", race, "TOPRIGHT", -8, y)
    bar:SetHeight(18)
    bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    bar:SetStatusBarColor(r, g, b, a)
    bar:SetMinMaxValues(0, 1)
    bar:SetValue(0)
    bar.bg = bar:CreateTexture(nil, "BACKGROUND")
    bar.bg:SetAllPoints(bar)
    bar.bg:SetColorTexture(1, 1, 1, 0.08)
    bar.text = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    bar.text:SetPoint("LEFT", bar, "LEFT", 4, 0)
    bar.value = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    bar.value:SetPoint("RIGHT", bar, "RIGHT", -4, 0)
    return bar
end

race.ghost = MakeBar(-22, 0.75, 0.6, 1, 0.45) -- see-through, like a racing ghost
race.live = MakeBar(-44, 1, 0.75, 0.2, 0.95)
race.ghost.text:SetText("Ghost")
race.live.text:SetText("You")

-- Cooldown timeline: the ghost's cooldowns (faded, top row) and yours
-- (bottom row), placed by the time in the fight they were used.
local tl = CreateFrame("Frame", nil, race)
tl:SetPoint("TOPLEFT", race, "TOPLEFT", 8, -66)
tl:SetPoint("TOPRIGHT", race, "TOPRIGHT", -8, -66)
tl:SetHeight(38)
tl.bg = tl:CreateTexture(nil, "BACKGROUND")
tl.bg:SetAllPoints(tl)
tl.bg:SetColorTexture(1, 1, 1, 0.05)
tl.mid = tl:CreateTexture(nil, "BORDER")
tl.mid:SetPoint("LEFT", tl, "LEFT", 0, 0)
tl.mid:SetPoint("RIGHT", tl, "RIGHT", 0, 0)
tl.mid:SetHeight(1)
tl.mid:SetColorTexture(1, 1, 1, 0.15)
tl.now = tl:CreateTexture(nil, "OVERLAY")
tl.now:SetSize(2, 38)
tl.now:SetColorTexture(1, 0.85, 0.3, 0.9)
race.tl = tl

local function SpellIconOf(id)
    local icon
    if C_Spell and C_Spell.GetSpellTexture then icon = C_Spell.GetSpellTexture(id) end
    if not icon and GetSpellTexture then icon = GetSpellTexture(id) end
    return icon or "Interface\\Icons\\INV_Misc_QuestionMark"
end

local function SpellNameOf(id)
    if C_Spell and C_Spell.GetSpellName then
        local n = C_Spell.GetSpellName(id)
        if n then return n end
    end
    if GetSpellInfo then
        local n = GetSpellInfo(id)
        if n then return n end
    end
    return "Spell " .. id
end

local function ItemIconOf(itemID)
    local icon
    if C_Item and C_Item.GetItemIconByID then icon = C_Item.GetItemIconByID(itemID) end
    if not icon and GetItemIcon then icon = GetItemIcon(itemID) end
    return icon
end

local function ItemNameOf(itemID)
    if C_Item and C_Item.GetItemNameByID then
        local n = C_Item.GetItemNameByID(itemID)
        if n then return n end
    end
    if GetItemInfo then return (GetItemInfo(itemID)) end
end

-- A cooldown mark is a spell, or an item (trinket) when cd.item is set
local function CdIcon(cd)
    return (cd.item and ItemIconOf(cd.item)) or SpellIconOf(cd.id)
end

local function CdName(cd)
    return (cd.item and ItemNameOf(cd.item)) or SpellNameOf(cd.id)
end

-- Frame around item marks: gold for trinkets, blue for potions, none for spells
local function CdFrameColor(cd)
    if not cd.item then return nil end
    if cd.kind == "potion" then return 0.3, 0.65, 1 end
    return 1, 0.82, 0.2 -- trinket (marks from 0.5 have no kind)
end

local function CdKindText(cd)
    if cd.kind == "potion" then return "Potion" end
    if cd.item then return "Trinket" end
    return nil
end

local markers = {}
local function Marker(i)
    if not markers[i] then
        local m = tl:CreateTexture(nil, "ARTWORK")
        m:SetSize(16, 16)
        m:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        -- Gold frame shown behind trinkets
        m.border = tl:CreateTexture(nil, "BORDER")
        m.border:SetPoint("TOPLEFT", m, "TOPLEFT", -2, 2)
        m.border:SetPoint("BOTTOMRIGHT", m, "BOTTOMRIGHT", 2, -2)
        m.border:SetColorTexture(1, 0.82, 0.2, 0.9)
        markers[i] = m
    end
    return markers[i]
end

-- span = how many seconds the strip covers
local function DrawTimeline(ghostCds, myCds, elapsed, span)
    local w = tl:GetWidth()
    if not w or w <= 0 then return end
    local n = 0
    local function place(list, y, alpha, faded, upTo)
        for _, cd in ipairs(list or {}) do
            if cd.t <= upTo then
                n = n + 1
                local m = Marker(n)
                m:SetTexture(CdIcon(cd))
                m:SetDesaturated(faded)
                m:SetAlpha(alpha)
                m:ClearAllPoints()
                m:SetPoint("CENTER", tl, "TOPLEFT", (cd.t / span) * w, y)
                m:Show()
                local r, g, b = CdFrameColor(cd)
                if r then m.border:SetColorTexture(r, g, b, 0.9) end
                m.border:SetAlpha(alpha)
                m.border:SetShown(r ~= nil)
            end
        end
    end
    place(ghostCds, -10, 0.5, true, span)   -- the ghost's whole run, ahead of time
    place(myCds, -28, 1, false, elapsed)     -- yours, as they happen
    for i = n + 1, #markers do markers[i]:Hide() markers[i].border:Hide() end
    tl.now:ClearAllPoints()
    tl.now:SetPoint("TOP", tl, "TOPLEFT", math.min(elapsed / span, 1) * w, 0)
end

race:SetScript("OnDragStart", function(self) self:StartMoving() end)
race:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local p, _, rp, x, y = self:GetPoint()
    db.pos = { p = p, rp = rp, x = x, y = y }
end)

------------------------------------------------------------------------
-- Results frame: shown after combat, when numbers are readable
------------------------------------------------------------------------

local results = CreateFrame("Frame", "DpsGhostResultsFrame", UIParent, "BackdropTemplate")
results:SetSize(340, 112)
results:SetPoint("TOP", race, "BOTTOM", 0, -8)
results:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
results:SetBackdropColor(0, 0, 0, 0.75)
results:SetBackdropBorderColor(0.7, 0.55, 1, 0.8)
results:EnableMouse(true)
results:Hide()

results.headline = results:CreateFontString(nil, "OVERLAY")
results.headline:SetFont("Fonts\\FRIZQT__.TTF", 18, "OUTLINE")
results.headline:SetPoint("TOP", 0, -10)
results.line1 = results:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
results.line1:SetPoint("TOP", results.headline, "BOTTOM", 0, -8)
results.line2 = results:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
results.line2:SetPoint("TOP", results.line1, "BOTTOM", 0, -6)
results.line3 = results:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
results.line3:SetPoint("TOP", results.line2, "BOTTOM", 0, -6)
results.line3:SetWidth(320)

-- Blizzard's close buttons go through the UI panel manager, which can refuse
-- to act in combat; our windows aren't protected, so just hide them directly.
-- Escape closes them too.
local function MakeClosable(frame, closeButton)
    if closeButton then
        closeButton:SetScript("OnClick", function() frame:Hide() end)
    end
    local name = frame:GetName()
    if name and UISpecialFrames then table.insert(UISpecialFrames, name) end
end

local close = CreateFrame("Button", nil, results, "UIPanelCloseButton")
close:SetPoint("TOPRIGHT", 2, 2)
MakeClosable(results, close)

local function ShowResults(headline, color, line1, line2, line3)
    if not db.results then
        Print(headline .. (line1 and (" - " .. line1) or ""))
        if line3 then Print(line3) end
        return
    end
    results.headline:SetText(headline)
    results.headline:SetTextColor(color[1], color[2], color[3])
    results.line1:SetText(line1 or "")
    results.line2:SetText(line2 or "")
    results.line3:SetText(line3 or "")
    -- The race bars hide when the fight ends: take their place then, so the
    -- panel shows where the bars were, not below the empty space.
    results:ClearAllPoints()
    if race:IsShown() then
        results:SetPoint("TOP", race, "BOTTOM", 0, -8)
    else
        results:SetPoint("TOP", race, "TOP", 0, 0)
    end
    results:Show()
    results.hideAt = GetTime() + 20
end

results:SetScript("OnUpdate", function(self)
    if self.hideAt and GetTime() > self.hideAt then self:Hide() end
end)

------------------------------------------------------------------------
-- Fights
------------------------------------------------------------------------

local fight       -- the fight in progress
local testRace    -- fake race for /ghost test

local function Ghost(key)
    return key and db.ghosts[key]
end

-- Races are boss encounters only: the game's ENCOUNTER_START / ENCOUNTER_END
-- events say exactly which boss it is and whether it was a kill.
-- One ghost per boss, difficulty and spec.
-- Dungeon or raid, from the instance (or, for old runs, the difficulty)
local function TypeFromDifficulty(difficultyID)
    if difficultyID == 1 or difficultyID == 2 then return "party" end
    if difficultyID and difficultyID > 2 then return "raid" end
    return nil
end

-- The boss's creature ID, for its portrait in the settings window. Taken
-- from the boss unit, or your target if its name matches the encounter.
local function NpcIdFromGUID(guid)
    if not guid or IsSecret(guid) then return nil end
    local kind, _, _, _, _, npcID = strsplit("-", guid)
    if kind == "Creature" or kind == "Vehicle" then return tonumber(npcID) end
end

-- Ghosts recorded before the boss was saved: look the boss up by name in
-- the Forever Dungeon Journal addon's data, if it's installed. Its table is
-- shared as ForeverDungeonJournal_NS.DB[instance].bosses = { {name, npcID, aliases} }
local function NpcIdFromJournal(bossName, instance)
    local ns = _G.ForeverDungeonJournal_NS
    if not (bossName and type(ns) == "table" and type(ns.DB) == "table") then return nil end
    local function search(dungeon)
        if type(dungeon) ~= "table" or type(dungeon.bosses) ~= "table" then return nil end
        for _, b in ipairs(dungeon.bosses) do
            if type(b) == "table" and b.npcID then
                if b.name == bossName then return b.npcID end
                for _, alias in ipairs(b.aliases or {}) do
                    if alias == bossName then return b.npcID end
                end
            end
        end
    end
    local id = instance and search(ns.DB[instance])
    if id then return id end
    for _, dungeon in pairs(ns.DB) do
        id = search(dungeon)
        if id then return id end
    end
end

local function CaptureBoss(f)
    if not f or f.npcID or (f.bossTries or 0) > 300 then return end
    f.bossTries = (f.bossTries or 0) + 1
    for _, unit in ipairs({ "boss1", "target", "focus" }) do
        if UnitExists(unit) then
            local name = UnitName(unit)
            local named = name and not IsSecret(name) and name == f.label
            if unit == "boss1" or named then
                local id = NpcIdFromGUID(UnitGUID(unit))
                if id then f.npcID = id return end
            end
        end
    end
end

local function BossStart(encounterID, name, difficultyID)
    if not db.enabled then return end
    -- A second boss pulled while the first is still up: one fight with two
    -- bosses. The game's damage meter gives one total for the whole fight,
    -- so it can't be split per boss: the race goes on until both are dead,
    -- and the result isn't saved as a ghost.
    -- (A fight left over from over 15 minutes ago lost its end event: drop it.)
    if fight and GetTime() - fight.start > 900 then
        fight = nil
        race:Hide()
    end
    if fight then
        if not fight.open[encounterID] then
            fight.open[encounterID] = true
            fight.multi = true
            fight.label = fight.label .. " + " .. (name or ("Boss " .. encounterID))
            race.title:SetText(fight.label)
        end
        return
    end
    local instName, instType = GetInstanceInfo()
    if IsSecret(instName) then instName = nil end
    if IsSecret(instType) or (instType ~= "party" and instType ~= "raid") then
        instType = TypeFromDifficulty(difficultyID)
    end
    fight = {
        start = GetTime(),
        key = string.format("boss:%d:%d:%d", encounterID, difficultyID or 0, SpecID()),
        label = name or ("Boss " .. encounterID),
        instance = instName,     -- e.g. "Stratholme"
        instanceType = instType, -- "party" (dungeon) or "raid"
        cds = {}, -- cooldowns used: { t = seconds into the fight, id = spellID }
        lastSession = BossSession.LastID(),
        open = { [encounterID] = true }, -- bosses in this fight not yet killed or reset
    }
    race.title:SetText(fight.label)
    race:Show()
    CaptureBoss(fight)
end

------------------------------------------------------------------------
-- Cooldown tracking: any spell or item you use with a cooldown of 30s or
-- more (big damage spells, trinkets, potions) is marked on the timeline.
------------------------------------------------------------------------

local MIN_CD = 30
local MAX_MARKS = 30
local isBigCd = {} -- [spellID] = true/false once known

local function CooldownSeconds(id)
    if GetSpellBaseCooldown then
        local ok, ms = pcall(GetSpellBaseCooldown, id)
        if ok and ms and not IsSecret(ms) and ms > 0 then return ms / 1000, true end
    end
    -- Items (potions, trinkets) have no base cooldown; check the live one
    local start, duration
    if C_Spell and C_Spell.GetSpellCooldown then
        local ok, info = pcall(C_Spell.GetSpellCooldown, id)
        if ok and type(info) == "table" then start, duration = info.startTime, info.duration end
    elseif GetSpellCooldown then
        start, duration = GetSpellCooldown(id)
    end
    if duration ~= nil and not IsSecret(duration) then return duration, false end
    return 0, false
end

local function IsBigCooldown(id)
    if isBigCd[id] ~= nil then return isBigCd[id] end
    local secs, fromBase = CooldownSeconds(id)
    local big = secs >= MIN_CD
    -- Remember yes answers, and no answers from the fixed base cooldown
    if big or fromBase then isBigCd[id] = big end
    return big
end

-- Trinkets: their cooldown belongs to the item, not the spell, so the spell
-- check below misses them. Match the cast against both trinket slots instead.
local TRINKET_SLOTS = { 13, 14 }

local function TrinketForSpell(spellID)
    for _, slot in ipairs(TRINKET_SLOTS) do
        local itemID = GetInventoryItemID("player", slot)
        if itemID and not IsSecret(itemID) then
            local useSpell
            if C_Item and C_Item.GetItemSpell then
                local _, sid = C_Item.GetItemSpell(itemID)
                useSpell = sid
            elseif GetItemSpell then
                local _, sid = GetItemSpell(itemID)
                useSpell = sid
            end
            if useSpell and useSpell == spellID then return itemID end
        end
    end
end

-- Potions: like trinkets, their cooldown belongs to the item. Learn which
-- spell each potion in your bags casts (kept for the session, so the last
-- potion of a stack is still recognized after it's gone from the bags).
local potionBySpell = {} -- [use spellID] = potion itemID
local potionsDirty = true
local Bag = C_Container or {}
local BagSlots = Bag.GetContainerNumSlots or GetContainerNumSlots
local BagItemID = Bag.GetContainerItemID or GetContainerItemID

local function IsPotion(itemID)
    if C_Item and C_Item.GetItemInfoInstant then
        local _, _, _, _, _, classID, subClassID = C_Item.GetItemInfoInstant(itemID)
        return classID == 0 and subClassID == 1 -- Consumable > Potion
    elseif GetItemInfoInstant then
        local _, _, _, _, _, classID, subClassID = GetItemInfoInstant(itemID)
        return classID == 0 and subClassID == 1
    end
    return false
end

local function ItemUseSpell(itemID)
    if C_Item and C_Item.GetItemSpell then
        local _, sid = C_Item.GetItemSpell(itemID)
        return sid
    elseif GetItemSpell then
        local _, sid = GetItemSpell(itemID)
        return sid
    end
end

local function ScanPotions()
    potionsDirty = false
    if not (BagSlots and BagItemID) then return end
    for bag = 0, 5 do
        local slots = BagSlots(bag) or 0
        if IsSecret(slots) then slots = 0 end
        for slot = 1, slots do
            local itemID = BagItemID(bag, slot)
            if itemID and not IsSecret(itemID) and IsPotion(itemID) then
                local sid = ItemUseSpell(itemID)
                if sid and not IsSecret(sid) then potionBySpell[sid] = itemID end
            end
        end
    end
end

local function OnSpellCast(spellID)
    local f = fight
    if not f then return end
    if spellID == nil or IsSecret(spellID) then Diag("castSpellHidden", true) return end
    Diag("castSpellHidden", false)
    local t = GetTime() - f.start

    local trinket = TrinketForSpell(spellID)
    if trinket then
        if #f.cds < MAX_MARKS then table.insert(f.cds, { t = t, id = spellID, item = trinket, kind = "trinket" }) end
        Diag("lastTrinket", string.format("%s at %s", tostring(ItemNameOf(trinket) or trinket), Clock(t)))
        return
    end

    if not potionBySpell[spellID] and potionsDirty then ScanPotions() end
    local potion = potionBySpell[spellID]
    if potion then
        if #f.cds < MAX_MARKS then table.insert(f.cds, { t = t, id = spellID, item = potion, kind = "potion" }) end
        Diag("lastPotion", string.format("%s at %s", tostring(ItemNameOf(potion) or potion), Clock(t)))
        return
    end

    -- Check a moment later, once the cooldown has started
    C_Timer.After(0.2, function()
        if #f.cds < MAX_MARKS and IsBigCooldown(spellID) then
            table.insert(f.cds, { t = t, id = spellID })
        end
    end)
end

-- "Rapid Fire 0:15 (ghost 0:12)" for the first few cooldowns the ghost used
local function CompareCooldowns(mine, ghostCds)
    if not ghostCds or #ghostCds == 0 then return nil end
    local firstMine = {}
    for _, cd in ipairs(mine or {}) do
        if not firstMine[cd.id] then firstMine[cd.id] = cd.t end
    end
    local parts, seen = {}, {}
    for _, cd in ipairs(ghostCds) do
        if not seen[cd.id] and #parts < 3 then
            seen[cd.id] = true
            local you = firstMine[cd.id]
            table.insert(parts, string.format("%s %s (ghost %s)", CdName(cd),
                you and Clock(you) or "not used", Clock(cd.t)))
        end
    end
    return table.concat(parts, "  -  ")
end

-- Your damage: handed straight to a bar. The game draws it; the addon never
-- reads it, which is what the rules allow in combat. Also records whether
-- this works, for /ghost probe.
local probeBar = CreateFrame("StatusBar", nil, UIParent)
probeBar:Hide()

local function FeedLive(bar, withText)
    local src = MySource(GetSession(SESSION_CURRENT))
    if not src then Diag("liveSourceFound", false) return end
    Diag("liveSourceFound", true)
    local ok, err = pcall(bar.SetValue, bar, src.totalAmount)
    if not ok then DiagError("live SetValue: " .. tostring(err)) end
    Diag("liveValueHidden", IsSecret(src.totalAmount))
    Diag("liveBarWorks", ok)
    if withText then
        local okT = pcall(race.live.value.SetText, race.live.value,
            IsSecret(src.amountPerSecond) and src.amountPerSecond or Short(src.amountPerSecond))
        Diag("liveTextWorks", okT)
        if not okT then race.live.value:SetText("") end
    end
end

-- Called every 0.1s during a fight
local function UpdateRace()
    local f = testRace or fight
    if not f then return end
    if fight and not testRace then CaptureBoss(fight) end -- until found
    local elapsed = GetTime() - f.start
    race.timer:SetText(Clock(elapsed))

    local g = testRace and testRace.ghost or Ghost(f.key)
    if f.multi then g = nil end -- two bosses: no single ghost to race

    -- Timeline covers the ghost's whole fight (or a minute+ with no ghost)
    local span = g and math.max(g.duration or 0, elapsed) * 1.05 or math.max(60, elapsed * 1.25)
    DrawTimeline(g and g.cds, f.cds, elapsed, span)

    if not g then
        race.ghost.value:SetText(f.multi and "two bosses at once" or "no ghost yet")
        race.ghost:SetValue(0)
        race.live.value:SetText(f.multi and "not counted" or "set one this fight")
        race.live:SetValue(0)
        if not testRace then FeedLive(probeBar, false) end
        return
    end

    -- Same scale for both bars: the ghost sits at 80%, so you can pass it
    local ghostSoFar = g.dps * math.min(elapsed, g.duration)
    local scale = math.max(ghostSoFar * 1.25, 1)
    race.ghost:SetMinMaxValues(0, scale)
    race.live:SetMinMaxValues(0, scale)
    race.ghost:SetValue(ghostSoFar)
    race.ghost.value:SetText(Short(g.dps) .. " DPS")

    if testRace then
        local mine = testRace.myDps * elapsed
        race.live:SetValue(mine)
        race.live.value:SetText(Short(testRace.myDps) .. " DPS")
        if elapsed > testRace.length then testRace = nil race:Hide() end
        return
    end

    FeedLive(race.live, true)
end

------------------------------------------------------------------------
-- Sharing: your best run on each boss is sent to your guild and group
-- (addon messages, out of combat only), and theirs are kept for the
-- Standings window. Only players with this addon take part.
--
-- Messages (fields split by "~"):
--   H~<protocol>~<class>             hello: "I'm here, send me your runs"
--   R~enc~diff~dps~dur~ts~class~type~boss~instance   one best run
------------------------------------------------------------------------

local Share = {
    PREFIX = "DPSGHOST",
    PROTOCOL = 1,
    DPS_CAP = 20000,      -- anything above this is not believable; dropped
    MAX_PLAYERS = 500,    -- players kept; the longest unseen are dropped
    SEND_EVERY = 1.2,     -- seconds between messages (the game throttles)
    WHISPER_AGAIN = 1800, -- re-send your runs to the same player after 30 min
    queue = {},
    whispered = {},       -- [player] = time we last sent them our runs
    onChange = nil,       -- set by the Standings window to refresh itself
}

function Share.MyName()
    -- ("UnitFullName and UnitFullName(...)" would keep only the first
    -- value, the name, and lose the realm)
    local name, realm
    if UnitFullName then name, realm = UnitFullName("player") end
    if not realm or realm == "" then
        local n2, r2 = UnitName("player")
        name = name or n2
        realm = r2
    end
    name = name or UnitName("player")
    realm = (realm and realm ~= "") and realm or (GetNormalizedRealmName and GetNormalizedRealmName()) or ""
    return realm ~= "" and (name .. "-" .. realm) or name
end

-- The sender as the game gives it; that's also what whispers need
function Share.FullName(sender)
    return sender
end

-- WoW Forever writes the same character as "Drog Mander" in one place and
-- "Drog-Mander" in another: compare names without spaces and dashes
local function NameKey(s)
    return (tostring(s or ""):gsub("[%s%-]", ""):lower())
end

function Share.IsMe(name)
    local k = NameKey(name)
    return k == NameKey(Share.MyName()) or k == NameKey(UnitName("player"))
        or (GetUnitName and k == NameKey(GetUnitName("player", true)))
end

-- How a name is shown in the Standings
function Share.Display(name)
    return (tostring(name):gsub("%-", " "))
end

function Share.MyClass()
    local _, class = UnitClass("player")
    return class or "WARRIOR"
end

local function Clean(s)
    return (tostring(s or ""):gsub("[~|]", "-"))
end

-- "boss:<encounter>:<difficulty>:<spec>" -> "<encounter>:<difficulty>"
function Share.BossKey(ghostKey)
    local enc, diff = ghostKey:match("^boss:(%d+):(%d+):")
    if enc then return enc .. ":" .. diff end
end

-- Your best run per boss (any spec)
function Share.MyBest()
    local best = {}
    for key, g in pairs(db.ghosts) do
        local bk = Share.BossKey(key)
        if bk and (not best[bk] or (g.dps or 0) > (best[bk].dps or 0)) then best[bk] = g end
    end
    return best
end

function Share.RunMessage(bk, g)
    local enc, diff = bk:match("^(%d+):(%d+)$")
    return string.format("R~%s~%s~%.1f~%d~%d~%s~%s~%s~%s", enc, diff, g.dps or 0,
        math.floor(g.duration or 0), g.ts or time(), Share.MyClass(), Clean(g.instanceType or ""),
        Clean(g.label):sub(1, 60), Clean(g.instance):sub(1, 60))
end

function Share.GroupChannel()
    if IsInGroup and LE_PARTY_CATEGORY_INSTANCE and IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then return "INSTANCE_CHAT" end
    if IsInRaid and IsInRaid() then return "RAID" end
    if IsInGroup and IsInGroup() then return "PARTY" end
end

function Share.Queue(msg, channel, target)
    if not db.share or not channel then return end
    if #Share.queue >= 400 then return end
    table.insert(Share.queue, { msg = msg, channel = channel, target = target })
end

-- To your guild and group (or only the group): who you are, then your runs
function Share.Announce(groupOnly)
    if not db or not db.share then return end
    local channels = {}
    if not groupOnly and IsInGuild and IsInGuild() then table.insert(channels, "GUILD") end
    local gc = Share.GroupChannel()
    if gc then table.insert(channels, gc) end
    local best = Share.MyBest()
    for _, ch in ipairs(channels) do
        Share.Queue("H~" .. Share.PROTOCOL .. "~" .. Share.MyClass(), ch)
        for bk, g in pairs(best) do Share.Queue(Share.RunMessage(bk, g), ch) end
    end
    Share.lastAnnounce = GetTime()
end

-- After a kill that set a new best
function Share.ShareRun(ghostKey)
    local bk = Share.BossKey(ghostKey)
    if not bk then return end
    local g = Share.MyBest()[bk]
    if not g then return end
    if IsInGuild and IsInGuild() then Share.Queue(Share.RunMessage(bk, g), "GUILD") end
    Share.Queue(Share.RunMessage(bk, g), Share.GroupChannel())
end

function Share.Send(item)
    local send = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
    if not send then return end
    local ok, res = pcall(send, Share.PREFIX, item.msg, item.channel, item.target)
    local good = ok and (res == nil or res == true or res == 0)
    local c = diag and diag.comm
    if c then
        c.sent = (c.sent or 0) + (good and 1 or 0)
        if not good then
            c.failed = (c.failed or 0) + 1
            c.lastFailure = string.format("%s %s: %s", item.channel, tostring(item.target or ""), tostring(res))
        end
    end
end

function Share.Store(full, f)
    local enc, diff, dps, dur, ts = tonumber(f[2]), tonumber(f[3]), tonumber(f[4]), tonumber(f[5]), tonumber(f[6])
    local class = f[7]
    if not (enc and diff and dps and dur and ts) then return end
    if dps <= 0 or dps > Share.DPS_CAP or dur < MIN_FIGHT or dur > 3600 then return end
    if not (RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]) then return end
    local p = db.standings[full]
    if not p then
        p = { runs = {} }
        db.standings[full] = p
    end
    p.class = class
    p.seen = time()
    local bk = enc .. ":" .. diff
    local old = p.runs[bk]
    if old and old.dps >= dps then return end
    p.runs[bk] = { dps = dps, duration = dur, ts = ts, instanceType = f[8] ~= "" and f[8] or nil,
        label = f[9] ~= "" and f[9] or nil, instance = f[10] ~= "" and f[10] or nil }
    return true
end

function Share.Prune()
    local list = {}
    for full, p in pairs(db.standings) do table.insert(list, { full = full, seen = p.seen or 0 }) end
    if #list <= Share.MAX_PLAYERS then return end
    table.sort(list, function(a, b) return a.seen > b.seen end)
    for i = Share.MAX_PLAYERS + 1, #list do db.standings[list[i].full] = nil end
end

function Share.OnMessage(prefix, text, channel, sender)
    if prefix ~= Share.PREFIX or not db then return end
    if IsSecret(text) or IsSecret(sender) or type(text) ~= "string" or type(sender) ~= "string" then return end
    local full = Share.FullName(sender)
    if diag and diag.comm then
        -- To check name matching from the saved data
        diag.comm.myName = Share.MyName()
        diag.comm.lastSender = full
    end
    if Share.IsMe(full) then return end
    local f = {}
    for part in (text .. "~"):gmatch("([^~]*)~") do table.insert(f, part) end
    local c = diag and diag.comm
    if c then
        c.received = (c.received or 0) + 1
        c.lastFrom = full .. " (" .. tostring(channel) .. ")"
    end
    if f[1] == "H" then
        -- Someone new (or not seen for a while): send them our runs
        local last = Share.whispered[full]
        if db.share and (not last or GetTime() - last > Share.WHISPER_AGAIN) then
            Share.whispered[full] = GetTime()
            for bk, g in pairs(Share.MyBest()) do Share.Queue(Share.RunMessage(bk, g), "WHISPER", full) end
        end
    elseif f[1] == "R" then
        if Share.Store(full, f) then
            Share.Prune()
            if Share.onChange then Share.onChange() end
        end
    end
end

do
    local reg = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
    if reg then pcall(reg, Share.PREFIX) end

    local cf = CreateFrame("Frame")
    cf:RegisterEvent("CHAT_MSG_ADDON")
    cf:RegisterEvent("PLAYER_ENTERING_WORLD")
    cf:RegisterEvent("GROUP_ROSTER_UPDATE")
    local groupSize = 0
    cf:SetScript("OnEvent", function(self, event, a1, a2, a3, a4)
        if event == "CHAT_MSG_ADDON" then
            local ok, err = pcall(Share.OnMessage, a1, a2, a3, a4)
            if not ok then DiagError("share: " .. tostring(err)) end
        elseif event == "PLAYER_ENTERING_WORLD" then
            if not Share.helloDone then
                Share.helloDone = true
                C_Timer.After(15, function() Share.Announce() end) -- once per login, after the rush
            end
        elseif event == "GROUP_ROSTER_UPDATE" then
            local n = GetNumGroupMembers and GetNumGroupMembers() or 0
            -- Someone joined: say hello to the group (at most once a minute)
            if n > groupSize and (not Share.lastAnnounce or GetTime() - Share.lastAnnounce > 60) then
                C_Timer.After(5, function() Share.Announce(true) end)
                Share.lastAnnounce = GetTime()
            end
            groupSize = n
        end
    end)

    -- Send the queue slowly, and never during combat or a boss fight
    local acc = 0
    cf:SetScript("OnUpdate", function(self, elapsed)
        acc = acc + elapsed
        if acc < Share.SEND_EVERY then return end
        acc = 0
        if #Share.queue == 0 or fight or UnitAffectingCombat("player") then return end
        Share.Send(table.remove(Share.queue, 1))
    end)
end

local function SaveRun(f, dps, total, duration)
    local key = f.key
    local g = db.ghosts[key]
    local run = { dps = dps, total = total, duration = duration, date = date("%Y-%m-%d"), ts = time(),
        label = f.label, cds = f.cds, instance = f.instance, instanceType = f.instanceType,
        npcID = f.npcID, spells = f.spells }
    db.history[key] = db.history[key] or {}
    table.insert(db.history[key], 1, run)
    while #db.history[key] > HISTORY do table.remove(db.history[key]) end
    if not g or dps > g.dps then
        db.ghosts[key] = run
        return true, g
    end
    -- The ghost stays, but fill in where it was if it predates that info
    g.instance = g.instance or f.instance
    g.instanceType = g.instanceType or f.instanceType
    g.npcID = g.npcID or f.npcID
    return false, g
end

local function FinishFight(f)
    -- Damage stays hidden until combat ends. Other mobs pulled during the
    -- boss can keep that going long after the kill, so wait as long as it
    -- takes (up to 10 min). Out of combat but still hidden (you died and the
    -- group fights on): keep trying for another minute.
    local inCombat = UnitAffectingCombat("player")
    local total, meterDur, from
    if not inCombat then total, meterDur, from = ReadFinishedFight() end
    if not total then
        f.waits = (f.waits or 0) + 1
        if not inCombat then f.idleWaits = (f.idleWaits or 0) + 1 end
        if f.waits < 1200 and (f.idleWaits or 0) < 120 then
            if f.waits == 6 and not fight then
                ShowResults(f.success and "Boss down!" or "Fight over", { 0.75, 0.6, 1 },
                    "Your result shows when combat ends.", "The game hides damage until then.")
            end
            C_Timer.After(0.5, function() FinishFight(f) end)
            return
        end
    end

    local dur = f.endTime - f.start -- the encounter's own length
    -- Fought on for a while after the boss: use the boss's own record. If
    -- there is none, the total includes the other mobs, so it can't count.
    local sessionID, mixed
    if total and GetTime() - f.endTime > 6 then
        local bossTotal, id = BossSession.Find(f, dur)
        if bossTotal then
            total, sessionID, from = bossTotal, id, "boss session"
        else
            mixed = true
        end
    end
    Diag("lastFight", string.format("%s: %s, %s, total %s, %.0fs, read from %s, %d cooldown marks%s",
        date("%H:%M:%S"), f.label, f.success and "kill" or "wipe", tostring(total), dur, tostring(from), #f.cds,
        mixed and ", mixed with other mobs" or ""))

    if not total then
        ShowResults("No result", { 0.7, 0.7, 0.7 }, "The game didn't share your damage for this fight.",
            "Type /ghost probe and tell the author.")
        return
    end
    if dur < MIN_FIGHT then return end -- too short to count
    local dps = total / dur
    if mixed and f.success and not f.multi then
        ShowResults("Other mobs - not counted", { 0.7, 0.7, 0.7 },
            meterDur and meterDur > 0 and string.format("%s DPS over the whole pull (%s)", Short(total / meterDur), Clock(meterDur))
                or f.label,
            "The game gave one total for the boss and the other mobs.")
        return
    end
    if mixed then -- multi-boss or wipe: show the average over the whole pull
        if not (meterDur and meterDur > 0) then meterDur = GetTime() - f.start end
        dps, dur = total / meterDur, meterDur
    end

    if f.multi then
        ShowResults("Two bosses at once - not counted", { 0.7, 0.7, 0.7 },
            string.format("%s DPS over %s on %s", Short(dps), Clock(dur), f.label),
            "The game gives one damage total for both bosses.",
            "Pull one boss at a time to set or race a ghost.")
        return
    end

    if not f.success then
        ShowResults("Wipe - not counted", { 1, 0.4, 0.4 },
            string.format("%s DPS over %s", Short(dps), Clock(dur)), "Only kills set ghosts.")
        return
    end

    f.spells = ReadSpells(sessionID) -- the spell breakdown, shown when you click the card
    local newBest, old = SaveRun(f, dps, total, dur)
    if newBest then Share.ShareRun(f.key) end
    local cdLine = old and CompareCooldowns(f.cds, old.cds)
    if not old then
        ShowResults("Ghost set!", { 0.75, 0.6, 1 }, string.format("%s DPS on %s", Short(dps), f.label),
            "Next time you'll race this run.",
            #f.cds > 0 and (#f.cds .. " cooldown(s) saved on the timeline") or nil)
    elseif newBest then
        ShowResults(string.format("Ghost beaten by %.1f%%!", (dps / old.dps - 1) * 100), { 0.3, 1, 0.4 },
            string.format("New best: %s DPS (was %s)", Short(dps), Short(old.dps)), f.label, cdLine)
        if db.sound then PlaySound(SOUNDKIT and SOUNDKIT.UI_EPICLOOT_TOAST or 31578, "Master") end
    else
        ShowResults(string.format("Ghost wins by %.1f%%", (1 - dps / old.dps) * 100), { 1, 0.75, 0.3 },
            string.format("You: %s DPS - Ghost: %s DPS", Short(dps), Short(old.dps)), f.label, cdLine)
    end
end

------------------------------------------------------------------------
-- Probe: records what the damage meter API returns on this client
------------------------------------------------------------------------

local function Probe()
    local p = { time = date("%H:%M:%S"), inCombat = UnitAffectingCombat("player") }
    p.hasDamageMeter = DM ~= nil
    if DM then
        p.functions = {}
        for k, v in pairs(DM) do if type(v) == "function" then table.insert(p.functions, k) end end
        table.sort(p.functions)
        if DM.IsDamageMeterAvailable then
            local ok, a = pcall(DM.IsDamageMeterAvailable)
            p.available = ok and tostring(a) or ("error: " .. tostring(a))
        end
        local session = GetSession(SESSION_CURRENT)
        p.sessionType = type(session)
        if type(session) == "table" then
            p.sources = type(session.combatSources) == "table" and #session.combatSources or "none"
            p.duration = IsSecret(session.durationSeconds) and "hidden" or tostring(session.durationSeconds)
            local src = MySource(session)
            if src then
                p.myTotal = IsSecret(src.totalAmount) and "hidden" or tostring(src.totalAmount)
                p.myDps = IsSecret(src.amountPerSecond) and "hidden" or tostring(src.amountPerSecond)
            else
                p.myTotal = "player not found"
            end
        end
        local spells = ReadSpells()
        p.spells = spells and #spells or "none"
        if DM.GetAvailableCombatSessions then
            local ok, list = pcall(DM.GetAvailableCombatSessions)
            p.sessionsListed = ok and type(list) == "table" and #list or ("error: " .. tostring(list))
        end
    end
    p.enums = (Enum and Enum.DamageMeterSessionType and Enum.DamageMeterType) and "present" or "missing"
    diag.probe = p
    Print(string.format("damage meter API %s, my damage %s, %s session(s). Saved for the author; /reload to write it to disk.",
        p.hasDamageMeter and "found" or "MISSING", tostring(p.myTotal or "-"), tostring(p.sessionsListed or "?")))
end

------------------------------------------------------------------------
-- Events
------------------------------------------------------------------------

local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:RegisterEvent("ENCOUNTER_START")
ev:RegisterEvent("ENCOUNTER_END")
ev:RegisterEvent("BAG_UPDATE")
if ev.RegisterUnitEvent then
    ev:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
else
    ev:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
end

ev:SetScript("OnEvent", function(self, event, a1, a2, a3, a4, a5)
    if event == "ADDON_LOADED" then
        if a1 ~= ADDON_NAME then return end
        DpsGhostDB = DpsGhostDB or {}
        db = DpsGhostDB
        for k, v in pairs(DEFAULTS) do if db[k] == nil then db[k] = v end end
        db.ghosts = db.ghosts or {}
        db.history = db.history or {}
        db.standings = db.standings or {} -- other players' best runs, by "Name-Realm"
        if db.standClass == nil then db.standClass = "all" end
        db.minimap = db.minimap or {}
        if db.minimap.angle == nil then db.minimap.angle = 200 end
        -- 0.1 could also record non-boss fights: records are bosses only now
        for key in pairs(db.ghosts) do if not key:find("^boss:") then db.ghosts[key] = nil end end
        for key in pairs(db.history) do if not key:find("^boss:") then db.history[key] = nil end end
        db.practice = nil
        -- Ghosts from before 0.6 don't know dungeon or raid: work it out
        -- from the difficulty saved in their key (boss:encounter:difficulty:spec)
        for key, g in pairs(db.ghosts) do
            if not g.instanceType then
                local diff = tonumber(key:match("^boss:%d+:(%d+):"))
                g.instanceType = TypeFromDifficulty(diff)
            end
        end
        if db.listFilter == nil then db.listFilter = "all" end
        if db.listSort == nil then db.listSort = "newest" end
        if db.listInstance == nil then db.listInstance = "all" end
        if db.listBoss == nil then db.listBoss = "all" end
        local meta = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
        db.diag = { version = meta and meta(ADDON_NAME, "Version") or "?", started = date("%Y-%m-%d %H:%M:%S"),
            hasDamageMeter = DM ~= nil, comm = {} }
        diag = db.diag
        if db.pos then
            race:ClearAllPoints()
            race:SetPoint(db.pos.p, UIParent, db.pos.rp, db.pos.x, db.pos.y)
        end
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        if a1 == "player" then OnSpellCast(a3) end
    elseif event == "BAG_UPDATE" then
        potionsDirty = true
    elseif event == "ENCOUNTER_START" then
        BossStart(a1, a2, a3)
        ScanPotions() -- learn the potions you're carrying into the fight
    elseif event == "ENCOUNTER_END" then
        if fight and fight.open[a1] then
            fight.open[a1] = nil
            if a5 ~= 1 then fight.wiped = true end
            if next(fight.open) then return end -- another boss is still up
            local f = fight
            fight = nil
            race:Hide()
            f.success = not f.wiped
            f.endTime = GetTime()
            C_Timer.After(1, function() FinishFight(f) end) -- let the meter settle
        end
    end
end)

local acc = 0
ev:SetScript("OnUpdate", function(self, elapsed)
    acc = acc + elapsed
    if acc < 0.1 then return end
    acc = 0
    if not (fight or testRace) then return end
    local ok, err = pcall(UpdateRace)
    if not ok then DiagError(err) end
end)

------------------------------------------------------------------------
-- Actions shared by the settings window, minimap button and commands
------------------------------------------------------------------------

local unlocked = false
local config, RefreshConfig -- settings window, built on first open

local function StartTest()
    -- Sample cooldowns: Rapid Fire and Arcane Power icons, a little apart
    testRace = { start = GetTime(), length = 12, myDps = 1050,
        cds = { { t = 3, id = 3045 }, { t = 4, id = 3045, item = 21180, kind = "trinket" },
            { t = 8, id = 12042 }, { t = 10, id = 3045, item = 13444, kind = "potion" } },
        ghost = { dps = 1000, duration = 12,
            cds = { { t = 2, id = 3045 }, { t = 2.5, id = 3045, item = 21180, kind = "trinket" },
                { t = 6, id = 12042 }, { t = 9, id = 3045, item = 13444, kind = "potion" } } } }
    race.title:SetText("Test race")
    race:Show()
end

local function SetUnlocked(v)
    unlocked = v
    race:EnableMouse(v)
    if v then
        race.title:SetText("Drag me - lock when done")
        race:Show()
    elseif not (fight or testRace) then
        race:Hide()
    end
    if config and config:IsShown() then RefreshConfig() end
end

local deleteArmedUntil = 0
local function DeleteAllGhosts()
    wipe(db.ghosts)
    wipe(db.history)
    Print("all ghosts deleted")
end

------------------------------------------------------------------------
-- Minimap button (left-click settings, right-click test race, drag to move)
------------------------------------------------------------------------

local ToggleConfig -- defined below

local mm = CreateFrame("Button", "DpsGhostMinimapButton", Minimap)
mm:SetSize(31, 31)
mm:SetFrameStrata("MEDIUM")
mm:SetFrameLevel(8)
mm:RegisterForClicks("LeftButtonUp", "RightButtonUp")
mm:RegisterForDrag("LeftButton")
mm:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

local mmBg = mm:CreateTexture(nil, "BACKGROUND")
mmBg:SetSize(20, 20)
mmBg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
mmBg:SetPoint("TOPLEFT", mm, "TOPLEFT", 7, -5)

local mmIcon = mm:CreateTexture(nil, "ARTWORK")
mmIcon:SetSize(17, 17)
mmIcon:SetPoint("TOPLEFT", mm, "TOPLEFT", 7, -6)
mmIcon:SetTexture(ICON)
mmIcon:SetTexCoord(0.05, 0.95, 0.05, 0.95)

local mmBorder = mm:CreateTexture(nil, "OVERLAY")
mmBorder:SetSize(53, 53)
mmBorder:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
mmBorder:SetPoint("TOPLEFT", mm, "TOPLEFT", 0, 0)
mm:Hide()

local function PositionMinimapButton()
    local angle = math.rad(db.minimap.angle)
    local radius = (Minimap:GetWidth() / 2) + 5
    mm:ClearAllPoints()
    mm:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

local function UpdateMinimapButton()
    if db.minimap.hide then mm:Hide() else mm:Show() PositionMinimapButton() end
end

mm:SetScript("OnDragStart", function(self)
    GameTooltip:Hide()
    self:SetScript("OnUpdate", function()
        local mx, my = Minimap:GetCenter()
        local px, py = GetCursorPosition()
        local scale = Minimap:GetEffectiveScale()
        db.minimap.angle = math.deg(math.atan2(py / scale - my, px / scale - mx))
        PositionMinimapButton()
    end)
end)
mm:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
mm:SetScript("OnClick", function(self, button)
    if button == "RightButton" then StartTest() else ToggleConfig() end
end)
mm:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("DPS Ghost Forever")
    GameTooltip:AddLine("|cffffffffLeft-click:|r settings", 0.8, 0.8, 0.8)
    GameTooltip:AddLine("|cffffffffRight-click:|r test race", 0.8, 0.8, 0.8)
    GameTooltip:AddLine("|cffffffffDrag:|r move this button", 0.8, 0.8, 0.8)
    GameTooltip:Show()
end)
mm:SetScript("OnLeave", function() GameTooltip:Hide() end)

-- Show the button once settings are loaded and the minimap has its size
mm:RegisterEvent("PLAYER_ENTERING_WORLD")
mm:SetScript("OnEvent", function()
    if db then UpdateMinimapButton() end
end)

------------------------------------------------------------------------
-- Settings window (/ghost)
------------------------------------------------------------------------

local refreshers = {}
local GHOST_ROWS = 3          -- ghosts shown per page in the settings window
local CONFIG_WIDTH = 560
local GHOST_ROW_WIDTH = CONFIG_WIDTH - 36

function RefreshConfig() -- assigns the local declared above
    for _, w in ipairs(refreshers) do w:Refresh() end
end

local function AddCheck(parent, x, y, label, get, set)
    local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    cb:SetSize(24, 24)
    cb:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    local t = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    t:SetPoint("LEFT", cb, "RIGHT", 2, 0)
    t:SetText(label)
    cb:SetScript("OnClick", function(self) set(self:GetChecked() and true or false) end)
    cb.Refresh = function(self) self:SetChecked(get()) end
    table.insert(refreshers, cb)
    return cb
end

-- Buttons in the style of the Dungeon Journal: dark box, thin gold border,
-- light text; the border brightens on hover.
local BTN_BORDER = { 0.62, 0.5, 0.28 }
local BTN_BORDER_HOVER = { 1, 0.82, 0.35 }

local function StyleButton(b)
    b:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 10,
        insets = { left = 2, right = 2, top = 2, bottom = 2 },
    })
    b:SetBackdropColor(0.09, 0.07, 0.05, 0.95)
    b:SetBackdropBorderColor(BTN_BORDER[1], BTN_BORDER[2], BTN_BORDER[3], 1)
    b:HookScript("OnEnter", function(self)
        self:SetBackdropBorderColor(BTN_BORDER_HOVER[1], BTN_BORDER_HOVER[2], BTN_BORDER_HOVER[3], 1)
        self:SetBackdropColor(0.16, 0.12, 0.07, 0.95)
    end)
    b:HookScript("OnLeave", function(self)
        self:SetBackdropBorderColor(BTN_BORDER[1], BTN_BORDER[2], BTN_BORDER[3], 1)
        self:SetBackdropColor(0.09, 0.07, 0.05, 0.95)
    end)
end

local function AddButton(parent, width, text, onClick)
    local b = CreateFrame("Button", nil, parent, "BackdropTemplate")
    b:SetSize(width, 24)
    StyleButton(b)
    local fs = b:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    fs:SetPoint("CENTER", b, "CENTER", 0, 0)
    b:SetFontString(fs)
    b:SetPushedTextOffset(1, -1)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    return b
end

-- Best runs, newest first
local FILTERS = {
    { value = "all",   text = "All" },
    { value = "party", text = "Dungeons" },
    { value = "raid",  text = "Raids" },
}

local SORTS = {
    { value = "newest",   text = "Newest first" },
    { value = "oldest",   text = "Oldest first" },
    { value = "instance", text = "By instance" },
    { value = "dps",      text = "Highest DPS" },
}

-- Older ghosts have only a date; newer ones also the exact time
local function When(g)
    return (g.date or "") .. string.format("%012d", g.ts or 0)
end

local function SortedGhosts()
    local list = {}
    for key, g in pairs(db.ghosts) do
        local typeOk = db.listFilter == "all" or g.instanceType == db.listFilter
        -- The instance filter only applies while showing dungeons or raids
        local instOk = db.listFilter == "all" or db.listInstance == "all"
            or (g.instance or "Unknown") == db.listInstance
        local bossOk = db.listFilter == "all" or db.listBoss == "all" or g.label == db.listBoss
        if typeOk and instOk and bossOk then
            table.insert(list, { key = key, g = g })
        end
    end
    -- Newest / oldest go by your latest kill of each boss, not by when its
    -- ghost was set: a kill where the ghost won still counts as recent
    for _, e in ipairs(list) do
        local h = db.history[e.key]
        e.last = When((h and h[1]) or e.g)
    end
    local s = db.listSort
    table.sort(list, function(a, b)
        if s == "oldest" then return a.last < b.last end
        if s == "newest" then return a.last > b.last end
        if s == "dps" then return (a.g.dps or 0) > (b.g.dps or 0) end
        if s == "instance" then
            -- Same instance together (A-Z, unknown last), then oldest kill first
            local ia, ib = a.g.instance or "~", b.g.instance or "~"
            if ia ~= ib then return ia < ib end
            return When(a.g) < When(b.g)
        end
        return When(a.g) > When(b.g) -- newest
    end)
    return list
end

-- Dropdown in the style of the Dungeon Journal's language picker: a dark
-- box with the current choice and a down arrow; clicking opens a list.
-- One list is shared by all dropdowns, so only one is ever open.
local dropMenu
local function DropMenu()
    if dropMenu then return dropMenu end
    local m = CreateFrame("Frame", "DpsGhostDropMenu", UIParent, "BackdropTemplate")
    m:SetFrameStrata("FULLSCREEN_DIALOG")
    m:SetClampedToScreen(true)
    m:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 10,
        insets = { left = 2, right = 2, top = 2, bottom = 2 },
    })
    m:SetBackdropColor(0.06, 0.05, 0.04, 0.97)
    m:SetBackdropBorderColor(BTN_BORDER[1], BTN_BORDER[2], BTN_BORDER[3], 1)
    m.items = {}
    m:Hide()
    dropMenu = m
    return m
end

local function OpenDropMenu(owner, options, current, onPick)
    local m = DropMenu()
    if m:IsShown() and m.owner == owner then m:Hide() return end
    m.owner = owner
    local width = owner:GetWidth()
    for i, o in ipairs(options) do
        local it = m.items[i]
        if not it then
            it = CreateFrame("Button", nil, m)
            it:SetHeight(20)
            it:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
            it.text = it:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            it.text:SetPoint("LEFT", it, "LEFT", 10, 0)
            it.check = it:CreateTexture(nil, "OVERLAY")
            it.check:SetSize(14, 14)
            it.check:SetPoint("RIGHT", it, "RIGHT", -8, 0)
            it.check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
            m.items[i] = it
        end
        it:ClearAllPoints()
        it:SetPoint("TOPLEFT", m, "TOPLEFT", 3, -4 - (i - 1) * 20)
        it:SetWidth(width - 6)
        local selected = o.value == current
        it.text:SetText(o.text)
        it.text:SetTextColor(selected and 1 or 0.9, selected and 0.82 or 0.9, selected and 0.2 or 0.9)
        it.check:SetShown(selected)
        it:SetScript("OnClick", function()
            m:Hide()
            onPick(o.value)
        end)
        it:Show()
    end
    for i = #options + 1, #m.items do m.items[i]:Hide() end
    m:SetSize(width, 8 + #options * 20)
    m:ClearAllPoints()
    m:SetPoint("TOPLEFT", owner, "BOTTOMLEFT", 0, -2)
    m:Show()
end

local function AddDropdown(parent, width, getOptions, get, set)
    local b = CreateFrame("Button", nil, parent, "BackdropTemplate")
    b:SetSize(width, 24)
    StyleButton(b)
    b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    b.text:SetPoint("LEFT", b, "LEFT", 10, 0)
    b.text:SetPoint("RIGHT", b, "RIGHT", -24, 0)
    b.text:SetJustifyH("LEFT")
    b.text:SetWordWrap(false) -- a long choice ends in "..." instead of a second line
    b.arrow = b:CreateTexture(nil, "OVERLAY")
    b.arrow:SetSize(16, 16)
    b.arrow:SetPoint("RIGHT", b, "RIGHT", -5, -1)
    b.arrow:SetTexture("Interface\\Buttons\\Arrow-Down-Up")
    b:SetScript("OnClick", function(self)
        OpenDropMenu(self, getOptions(), get(), function(v)
            set(v)
            RefreshConfig()
        end)
    end)
    b.Refresh = function(self)
        local cur = get()
        self.text:SetText(cur)
        for _, o in ipairs(getOptions()) do
            if o.value == cur then self.text:SetText(o.text) end
        end
    end
    table.insert(refreshers, b)
    return b
end

-- Look shared by the window's sections: WoW's fantasy heading font and a
-- thin gold divider, like Blizzard's journal and guide windows.
local HEADING_FONT = "Fonts\\MORPHEUS.TTF"
local GOLD = { 1, 0.82, 0.2 }

local function Heading(parent, text, size)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    fs:SetFont(HEADING_FONT, size or 18, "")
    fs:SetTextColor(GOLD[1], GOLD[2], GOLD[3])
    fs:SetShadowOffset(1, -1)
    fs:SetText(text)
    return fs
end

local function Divider(parent, y)
    local line = parent:CreateTexture(nil, "ARTWORK")
    line:SetPoint("TOPLEFT", parent, "TOPLEFT", 16, y)
    line:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -16, y)
    line:SetHeight(1)
    line:SetColorTexture(GOLD[1], GOLD[2], GOLD[3], 0.35)
    return line
end

-- A small "LABEL  value" stat, like the Hunter's Field Guide header
local function Stat(parent, label)
    local s = CreateFrame("Frame", nil, parent)
    s:SetSize(100, 34)
    s.label = s:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    s.label:SetPoint("TOPLEFT", s, "TOPLEFT", 0, 0)
    s.label:SetText(label)
    s.value = s:CreateFontString(nil, "OVERLAY")
    s.value:SetFont(HEADING_FONT, 17, "")
    s.value:SetTextColor(1, 1, 1)
    s.value:SetPoint("TOPLEFT", s.label, "BOTTOMLEFT", 0, -2)
    return s
end

------------------------------------------------------------------------
-- Spell breakdown: click a ghost's card to see its damage by spell, like
-- a damage meter. Opens beside the settings window.
------------------------------------------------------------------------

local SPELL_ROW_H = 22
local SPELL_TOP = 84 -- where the first spell row starts
local CARD_BORDER = { 0.8, 0.65, 0.3 }
local details

local function IsMelee(id) return id == 0 or id == 6603 end

local function SpellLabel(s)
    local name = IsMelee(s.id) and "Melee" or SpellNameOf(s.id)
    if s.pet then name = name .. " |cff999999(" .. s.pet .. ")|r" end
    return name
end

local function BuildDetails(parent)
    local d = CreateFrame("Frame", "DpsGhostDetails", parent, "BackdropTemplate")
    d:SetSize(360, 140)
    d:SetPoint("TOPLEFT", parent, "TOPRIGHT", 4, 0)
    d:EnableMouse(true)
    d:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 14,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    d:SetBackdropColor(0.06, 0.05, 0.08, 0.96)
    d:SetBackdropBorderColor(CARD_BORDER[1], CARD_BORDER[2], CARD_BORDER[3], 0.95)

    local close = CreateFrame("Button", nil, d, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", d, "TOPRIGHT", -2, -2)
    MakeClosable(d, close)

    d.title = Heading(d, "", 18)
    d.title:SetPoint("TOPLEFT", d, "TOPLEFT", 14, -12)
    d.title:SetPoint("RIGHT", close, "LEFT", -4, 0)
    d.title:SetJustifyH("LEFT")
    d.title:SetWordWrap(false)
    d.sub = d:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    d.sub:SetPoint("TOPLEFT", d.title, "BOTTOMLEFT", 0, -4)

    local line = d:CreateTexture(nil, "ARTWORK")
    line:SetPoint("TOPLEFT", d, "TOPLEFT", 12, -56)
    line:SetPoint("TOPRIGHT", d, "TOPRIGHT", -12, -56)
    line:SetHeight(1)
    line:SetColorTexture(GOLD[1], GOLD[2], GOLD[3], 0.35)
    local head = Heading(d, "Damage by spell", 14)
    head:SetPoint("TOPLEFT", d, "TOPLEFT", 14, -62)

    d.empty = d:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    d.empty:SetPoint("TOPLEFT", d, "TOPLEFT", 14, -SPELL_TOP - 4)
    d.empty:SetPoint("RIGHT", d, "RIGHT", -14, 0)
    d.empty:SetJustifyH("LEFT")
    d.empty:SetText("No spell breakdown saved for this kill.\n" ..
        "Kills from before version 0.13 don't have one: kill this boss again to record it.")

    d.rows = {}
    for i = 1, SPELLS_KEPT do
        local r = CreateFrame("Frame", nil, d)
        r:SetHeight(SPELL_ROW_H - 2)
        r:SetPoint("TOPLEFT", d, "TOPLEFT", 12, -SPELL_TOP - (i - 1) * SPELL_ROW_H)
        r:SetPoint("RIGHT", d, "RIGHT", -12, 0)
        r.icon = r:CreateTexture(nil, "ARTWORK")
        r.icon:SetSize(SPELL_ROW_H - 2, SPELL_ROW_H - 2)
        r.icon:SetPoint("LEFT", r, "LEFT", 0, 0)
        r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        r.bar = CreateFrame("StatusBar", nil, r)
        r.bar:SetPoint("TOPLEFT", r.icon, "TOPRIGHT", 3, 0)
        r.bar:SetPoint("BOTTOMRIGHT", r, "BOTTOMRIGHT", 0, 0)
        r.bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
        r.bar.bg = r.bar:CreateTexture(nil, "BACKGROUND")
        r.bar.bg:SetAllPoints(r.bar)
        r.bar.bg:SetColorTexture(1, 1, 1, 0.06)
        r.name = r.bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        r.name:SetPoint("LEFT", r.bar, "LEFT", 4, 0)
        r.amount = r.bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        r.amount:SetPoint("RIGHT", r.bar, "RIGHT", -4, 0)
        r.name:SetPoint("RIGHT", r.amount, "LEFT", -6, 0)
        r.name:SetJustifyH("LEFT")
        r.name:SetWordWrap(false)
        -- Bright text with a dark shadow so names read clearly on the bars
        for _, fs in ipairs({ r.name, r.amount }) do
            fs:SetTextColor(1, 1, 1)
            fs:SetShadowColor(0, 0, 0, 1)
            fs:SetShadowOffset(1, -1)
        end
        r:EnableMouse(true)
        r:SetScript("OnEnter", function(self)
            local s = self.spell
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(SpellLabel(s))
            GameTooltip:AddLine(string.format("%s damage (%.1f%% of your total)", Short(s.amt),
                self.total > 0 and s.amt / self.total * 100 or 0), 1, 1, 1)
            if self.dur and self.dur > 0 then
                GameTooltip:AddLine(Short(s.amt / self.dur) .. " DPS over the fight", 1, 1, 1)
            end
            GameTooltip:Show()
        end)
        r:SetScript("OnLeave", function() GameTooltip:Hide() end)
        r:Hide()
        d.rows[i] = r
    end
    d:Hide()
    parent:HookScript("OnHide", function() d:Hide() end)
    return d
end

-- Open (or close, if it already shows this ghost) the breakdown for a ghost
local function ShowDetails(parent, g)
    details = details or BuildDetails(parent)
    local d = details
    if d:IsShown() and d.g == g then d:Hide() return end
    if Share.win then Share.win:Hide() end -- they share the spot beside the window
    d.g = g
    d.title:SetText(g.label or "?")
    d.sub:SetText(string.format("|cffffd100%s DPS|r  |cff888888-  %s damage  -  kill time %s  -  %s|r",
        Short(g.dps or 0), Short(g.total or 0), Clock(g.duration or 0), g.date or "?"))

    local spells = g.spells or {}
    local top = spells[1] and spells[1].amt or 1
    local sum = 0
    for _, s in ipairs(spells) do sum = sum + s.amt end
    local total = (g.total and g.total > 0) and g.total or sum
    for i, r in ipairs(d.rows) do
        local s = spells[i]
        if s then
            r.spell, r.total, r.dur = s, total, g.duration
            r.icon:SetTexture(s.id == 0 and "Interface\\Icons\\INV_Sword_04" or SpellIconOf(s.id))
            r.bar:SetMinMaxValues(0, top)
            r.bar:SetValue(s.amt)
            if s.pet then
                r.bar:SetStatusBarColor(0.45, 0.8, 0.45, 0.6) -- pet / guardian damage
            else
                r.bar:SetStatusBarColor(0.75, 0.6, 1, 0.6)
            end
            r.name:SetText(SpellLabel(s))
            r.amount:SetText(string.format("%s  |cffffd100%.1f%%|r", Short(s.amt),
                total > 0 and s.amt / total * 100 or 0))
            r:Show()
        else
            r:Hide()
        end
    end
    d.empty:SetShown(#spells == 0)
    d:SetHeight(SPELL_TOP + math.max(#spells, 2) * SPELL_ROW_H + 12)
    d:Show()
end

------------------------------------------------------------------------
-- Standings window: best runs on one boss from you and every player who
-- shared theirs (guild and group members with this addon)
------------------------------------------------------------------------

local ToggleStandings
do
    local ROWS, ROW_H, WIDTH = 15, 22, 480
    local win, page = nil, 1

    local function ClassColor(class)
        local c = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
        if c then return c.r, c.g, c.b end
        return 0.8, 0.8, 0.8
    end

    local function ClassName(class)
        return (LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[class]) or class
    end

    -- Every boss with a run from you or anyone: [bossKey] = { label, instance, entries }
    local function Collect()
        local bosses = {}
        local function Add(bk, e)
            local b = bosses[bk]
            if not b then
                b = { entries = {} }
                bosses[bk] = b
            end
            b.label = b.label or e.label
            b.instance = b.instance or e.instance
            table.insert(b.entries, e)
        end
        local me = Share.MyName()
        for bk, g in pairs(Share.MyBest()) do
            Add(bk, { name = me, class = Share.MyClass(), dps = g.dps or 0, duration = g.duration or 0,
                date = g.date, label = g.label, instance = g.instance, me = true })
        end
        for full, p in pairs(db.standings) do
            -- Your own runs echoed back by an earlier version: drop them
            if Share.IsMe(full) then db.standings[full] = nil p = { runs = {} } end
            for bk, r in pairs(p.runs or {}) do
                Add(bk, { name = full, class = p.class, dps = r.dps, duration = r.duration,
                    date = r.ts and date("%Y-%m-%d", r.ts), label = r.label, instance = r.instance })
            end
        end
        return bosses
    end

    local function InstanceOptions(bosses)
        local seen, names = {}, {}
        for _, b in pairs(bosses) do
            local n = b.instance or "Unknown"
            if not seen[n] then seen[n] = true table.insert(names, n) end
        end
        table.sort(names)
        local opts = {}
        for _, n in ipairs(names) do table.insert(opts, { value = n, text = n }) end
        return opts
    end

    local function BossOptions(bosses)
        local opts = {}
        for bk, b in pairs(bosses) do
            if (b.instance or "Unknown") == db.standInst then
                table.insert(opts, { value = bk, text = b.label or ("Boss " .. bk) })
            end
        end
        table.sort(opts, function(a, b) return a.text < b.text end)
        return opts
    end

    -- Keep the chosen instance and boss valid as data comes and goes
    local function FixSelection(bosses)
        local insts = InstanceOptions(bosses)
        local okInst = false
        for _, o in ipairs(insts) do if o.value == db.standInst then okInst = true end end
        if not okInst then db.standInst = insts[1] and insts[1].value or nil end
        local bs = BossOptions(bosses)
        local okBoss = false
        for _, o in ipairs(bs) do if o.value == db.standBoss then okBoss = true end end
        if not okBoss then db.standBoss = bs[1] and bs[1].value or nil end
    end

    local CLASS_FILTERS = {
        { value = "all",  text = "All classes" },
        { value = "mine", text = "My class" },
    }

    local function Build()
        local f = CreateFrame("Frame", "DpsGhostStandings", UIParent, "BackdropTemplate")
        f:SetPoint("CENTER", UIParent, "CENTER", 0, 40)
        f:SetFrameStrata("DIALOG")
        f:SetMovable(true)
        f:EnableMouse(true)
        f:RegisterForDrag("LeftButton")
        f:SetScript("OnDragStart", f.StartMoving)
        f:SetScript("OnDragStop", f.StopMovingOrSizing)
        f:SetClampedToScreen(true)
        f:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8X8",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 14,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        f:SetBackdropColor(0.05, 0.04, 0.08, 0.96)
        f:SetBackdropBorderColor(CARD_BORDER[1], CARD_BORDER[2], CARD_BORDER[3], 1)

        local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
        close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -2, -2)
        MakeClosable(f, close)

        local title = Heading(f, "Standings", 20)
        title:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -14)
        local sub = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -3)
        sub:SetText("|cffaaaaaaBest runs from players with DPS Ghost Forever in your guild and groups.|r")

        local y = -62
        local instLabel = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        instLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 16, y - 6)
        instLabel:SetText("Instance")
        local instB = AddDropdown(f, 160, function() return InstanceOptions(Collect()) end,
            function() return db.standInst or "-" end,
            function(v) db.standInst = v db.standBoss = nil page = 1 end)
        instB:SetPoint("LEFT", instLabel, "RIGHT", 8, 0)
        local bossLabel = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        bossLabel:SetPoint("LEFT", instB, "RIGHT", 14, 0)
        bossLabel:SetText("Boss")
        local bossB = AddDropdown(f, 180, function() return BossOptions(Collect()) end,
            function() return db.standBoss or "-" end, function(v) db.standBoss = v page = 1 end)
        bossB:SetPoint("LEFT", bossLabel, "RIGHT", 8, 0)
        y = y - 30

        local classLabel = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        classLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 16, y - 6)
        classLabel:SetText("Class")
        local classB = AddDropdown(f, 130, function() return CLASS_FILTERS end,
            function() return db.standClass end, function(v) db.standClass = v page = 1 end)
        classB:SetPoint("LEFT", classLabel, "RIGHT", 8, 0)
        local count = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        count:SetPoint("TOPRIGHT", f, "TOPRIGHT", -16, y - 8)
        y = y - 34

        local rows = {}
        for i = 1, ROWS do
            local r = CreateFrame("Frame", nil, f)
            r:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
            r:SetSize(WIDTH - 24, ROW_H - 2)
            r.rank = r:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            r.rank:SetPoint("LEFT", r, "LEFT", 0, 0)
            r.rank:SetWidth(30)
            r.rank:SetJustifyH("RIGHT")
            r.bar = CreateFrame("StatusBar", nil, r)
            r.bar:SetPoint("LEFT", r, "LEFT", 36, 0)
            r.bar:SetPoint("RIGHT", r, "RIGHT", -96, 0)
            r.bar:SetHeight(ROW_H - 4)
            r.bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
            r.bar.bg = r.bar:CreateTexture(nil, "BACKGROUND")
            r.bar.bg:SetAllPoints(r.bar)
            r.bar.bg:SetColorTexture(1, 1, 1, 0.06)
            r.name = r.bar:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            r.name:SetPoint("LEFT", r.bar, "LEFT", 6, 0)
            r.name:SetShadowOffset(1, -1)
            r.dps = r.bar:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            r.dps:SetPoint("RIGHT", r.bar, "RIGHT", -6, 0)
            r.dps:SetShadowOffset(1, -1)
            r.info = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
            r.info:SetPoint("RIGHT", r, "RIGHT", 0, 0)
            r:EnableMouse(true)
            r:SetScript("OnEnter", function(self)
                if not self.e then return end
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetText(Share.Display(self.e.name))
                GameTooltip:AddLine(ClassName(self.e.class), ClassColor(self.e.class))
                GameTooltip:AddLine(string.format("%s DPS, kill time %s", Short(self.e.dps), Clock(self.e.duration)), 1, 1, 1)
                GameTooltip:AddLine("Set on " .. (self.e.date or "?"), 0.7, 0.7, 0.7)
                GameTooltip:Show()
            end)
            r:SetScript("OnLeave", function() GameTooltip:Hide() end)
            rows[i] = r
            y = y - ROW_H
        end

        local empty = f:CreateFontString(nil, "OVERLAY", "GameFontDisable")
        empty:SetPoint("TOPLEFT", rows[1], "TOPLEFT", 8, -4)
        empty:SetWidth(WIDTH - 40)
        empty:SetJustifyH("LEFT")

        y = y - 8
        local prevB = AddButton(f, 24, "<", function() page = page - 1 RefreshConfig() end)
        prevB:SetPoint("TOPLEFT", f, "TOPLEFT", 16, y)
        local pageText = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        pageText:SetPoint("LEFT", prevB, "RIGHT", 6, 0)
        local nextB = AddButton(f, 24, ">", function() page = page + 1 RefreshConfig() end)
        nextB:SetPoint("LEFT", pageText, "RIGHT", 6, 0)

        local shareB = AddButton(f, 110, "Share now", function()
            Share.whispered = {}
            Share.Announce()
            Print("sharing your best runs with your guild and group.")
        end)
        shareB:SetPoint("TOPRIGHT", f, "TOPRIGHT", -16, y)
        y = y - 30
        local shareCb = AddCheck(f, 12, y, "Share my best runs with my guild and group",
            function() return db.share end, function(v) db.share = v end)
        y = y - 30

        local list = { Refresh = function()
            if not f:IsShown() then return end
            local bosses = Collect()
            FixSelection(bosses)
            local b = db.standBoss and bosses[db.standBoss]
            local myClass = Share.MyClass()
            local entries = {}
            local players = {}
            for _, bb in pairs(bosses) do
                for _, e in ipairs(bb.entries) do players[e.name] = true end
            end
            if b then
                for _, e in ipairs(b.entries) do
                    if db.standClass == "all" or e.class == myClass then table.insert(entries, e) end
                end
            end
            table.sort(entries, function(a, c) return a.dps > c.dps end)
            local np = 0
            for _ in pairs(players) do np = np + 1 end
            count:SetText(np == 1 and "1 player" or (np .. " players"))

            local pages = math.max(1, math.ceil(#entries / ROWS))
            page = math.max(1, math.min(page, pages))
            pageText:SetText(pages > 1 and string.format("page %d / %d", page, pages) or "")
            prevB:SetShown(pages > 1 and page > 1)
            nextB:SetShown(pages > 1 and page < pages)

            if not b then
                empty:SetText("No runs yet. Kill a dungeon or raid boss, and runs from guild and group members with the addon show up here.")
            elseif #entries == 0 then
                empty:SetText("Nobody of your class has a run on this boss yet.")
            end
            empty:SetShown(not b or #entries == 0)

            local top = entries[1] and entries[1].dps or 1
            for i = 1, ROWS do
                local r = rows[i]
                local rank = (page - 1) * ROWS + i
                local e = entries[rank]
                r.e = e
                if not e then
                    r:Hide()
                else
                    local cr, cg, cb = ClassColor(e.class)
                    local rc = (rank == 1 and "|cffffd100") or (rank == 2 and "|cffd8d8e8")
                        or (rank == 3 and "|cffe0915a") or "|cff9d9d9d"
                    r.rank:SetText(rc .. rank .. ".|r")
                    r.bar:SetMinMaxValues(0, top)
                    r.bar:SetValue(e.dps)
                    r.bar:SetStatusBarColor(cr, cg, cb, e.me and 0.85 or 0.55)
                    local shown = Share.Display(e.name)
                    r.name:SetText(e.me and ("|cffffd100" .. shown .. " (you)|r") or shown)
                    r.dps:SetText(Short(e.dps) .. " DPS")
                    r.info:SetText(string.format("%s  %s", Clock(e.duration), (e.date or ""):sub(6)))
                    r:Show()
                end
            end
        end }
        table.insert(refreshers, list)
        Share.onChange = function() if f:IsShown() then list.Refresh() end end

        f:SetSize(WIDTH, -y + 8)
        f:SetScript("OnShow", RefreshConfig)
        f:HookScript("OnHide", function() if dropMenu then dropMenu:Hide() end end)
        f:Hide()
        return f
    end

    ToggleStandings = function()
        win = win or Build()
        Share.win = win
        if win:IsShown() then win:Hide() return end
        -- Beside the settings window when it's open (in the spell
        -- breakdown's place), otherwise in the middle of the screen
        win:ClearAllPoints()
        win.docked = config and config:IsShown()
        if win.docked then
            if details then details:Hide() end
            win:SetPoint("TOPLEFT", config, "TOPRIGHT", 4, 0)
        else
            win:SetPoint("CENTER", UIParent, "CENTER", 0, 40)
        end
        win:Show()
        win:Raise()
    end
end

local function BuildConfig()
    -- WoW's portrait window (round icon in the corner); plain window as fallback
    local ok, f = pcall(CreateFrame, "Frame", "DpsGhostConfig", UIParent, "PortraitFrameTemplate")
    local hasPortraitFrame = ok and f
    if not hasPortraitFrame then
        f = CreateFrame("Frame", "DpsGhostConfig", UIParent, "BasicFrameTemplateWithInset")
    end
    f:SetPoint("CENTER")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    MakeClosable(f, f.CloseButton or _G["DpsGhostConfigCloseButton"])

    -- Title in the title bar
    if f.SetTitle then
        f:SetTitle("DPS Ghost Forever")
    else
        local title = f.TitleText or f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        if not f.TitleText then title:SetPoint("TOP", f, "TOP", 0, -6) end
        title:SetText("DPS Ghost Forever")
    end

    -- Round portrait with the addon's icon
    local portrait = (f.PortraitContainer and f.PortraitContainer.portrait) or f.portrait
    if not portrait then
        local ring = f:CreateTexture(nil, "OVERLAY", nil, 2)
        ring:SetSize(66, 66)
        ring:SetPoint("TOPLEFT", f, "TOPLEFT", -14, 14)
        ring:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
        ring:SetTexCoord(0, 0.6, 0, 0.6)
        portrait = f:CreateTexture(nil, "OVERLAY", nil, 1)
        portrait:SetSize(42, 42)
        portrait:SetPoint("TOPLEFT", f, "TOPLEFT", -6, 6)
    end
    if SetPortraitToTexture then
        pcall(SetPortraitToTexture, portrait, ICON)
    else
        portrait:SetTexture(ICON)
    end

    -- Background: a soft dark wash with a faint purple glow at the top
    local wash = f:CreateTexture(nil, "BACKGROUND", nil, 1)
    wash:SetPoint("TOPLEFT", f, "TOPLEFT", 4, -24)
    wash:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -4, 4)
    wash:SetColorTexture(0.05, 0.04, 0.08, 0.55)
    local glow = f:CreateTexture(nil, "BACKGROUND", nil, 2)
    glow:SetPoint("TOPLEFT", f, "TOPLEFT", 4, -24)
    glow:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -24)
    glow:SetHeight(120)
    glow:SetColorTexture(1, 1, 1, 1)
    if glow.SetGradient and CreateColor then
        glow:SetGradient("VERTICAL", CreateColor(0.7, 0.55, 1, 0), CreateColor(0.7, 0.55, 1, 0.18))
    else
        glow:SetAlpha(0.06)
    end

    -- Header: big title next to the portrait, then your totals
    local y = -32
    local bigTitle = Heading(f, "Your Ghosts", 24)
    bigTitle:SetPoint("TOPLEFT", f, "TOPLEFT", 66, y)
    local sub = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sub:SetPoint("TOPLEFT", bigTitle, "BOTTOMLEFT", 0, -2)
    sub:SetText("|cffaaaaaaRace your best kills.|r")

    local statBosses = Stat(f, "BOSSES")
    statBosses:SetPoint("TOPRIGHT", f, "TOPRIGHT", -230, y + 2)
    local statBest = Stat(f, "BEST DPS")
    statBest:SetPoint("LEFT", statBosses, "RIGHT", 0, 0)
    local statKills = Stat(f, "KILLS")
    statKills:SetPoint("LEFT", statBest, "RIGHT", 0, 0)
    table.insert(refreshers, { Refresh = function()
        local bosses, best, kills = 0, 0, 0
        for key, g in pairs(db.ghosts) do
            bosses = bosses + 1
            best = math.max(best, g.dps or 0)
            kills = kills + #(db.history[key] or {})
        end
        statBosses.value:SetText(bosses)
        statBest.value:SetText(best > 0 and Short(best) or "-")
        statKills.value:SetText(kills)
    end })
    y = y - 50
    Divider(f, y)
    y = y - 10

    -- Settings section
    local setHead = Heading(f, "Settings", 15)
    setHead:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
    y = y - 22
    AddCheck(f, 16, y, "Enabled", function() return db.enabled end, function(v) db.enabled = v end)
    AddCheck(f, 200, y, "Sound on new best", function() return db.sound end, function(v) db.sound = v end)
    AddCheck(f, 384, y, "Minimap button", function() return not db.minimap.hide end,
        function(v) db.minimap.hide = not v; UpdateMinimapButton() end)
    y = y - 26
    AddCheck(f, 16, y, "Show results panel after fights",
        function() return db.results end, function(v) db.results = v end)
    local info = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    info:SetPoint("TOPRIGHT", f, "TOPRIGHT", -20, y - 6)
    info:SetText("Records dungeon and raid boss kills only.")
    y = y - 32

    local test = AddButton(f, 110, "Test race", function()
        if unlocked then SetUnlocked(false) end
        StartTest()
    end)
    test:SetPoint("TOPLEFT", f, "TOPLEFT", 16, y)
    local move = AddButton(f, 120, "", function() SetUnlocked(not unlocked) end)
    move:SetPoint("LEFT", test, "RIGHT", 8, 0)
    move.Refresh = function(self) self:SetText(unlocked and "Lock bars" or "Move bars") end
    table.insert(refreshers, move)
    local standB = AddButton(f, 120, "Standings", function() ToggleStandings() end)
    standB:SetPoint("LEFT", move, "RIGHT", 8, 0)
    y = y - 34
    Divider(f, y)
    y = y - 10

    local header = Heading(f, "Best Runs", 15)
    header:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)

    -- Paging, when there are more ghosts than rows
    local page = 1
    local pageText = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    pageText:SetPoint("TOPRIGHT", f, "TOPRIGHT", -62, y - 2)
    local prevB = AddButton(f, 24, "<", function() page = page - 1 RefreshConfig() end)
    prevB:SetPoint("RIGHT", pageText, "LEFT", -6, 0)
    local nextB = AddButton(f, 24, ">", function() page = page + 1 RefreshConfig() end)
    nextB:SetPoint("TOPRIGHT", f, "TOPRIGHT", -18, y + 4)
    y = y - 24

    -- Show / Sort / Instance dropdowns, in the Dungeon Journal's style.
    -- Instance only appears while Show is Dungeons or Raids.
    local showLabel = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    showLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 20, y - 6)
    showLabel:SetText("Show")
    local showB = AddDropdown(f, 130, function() return FILTERS end,
        function() return db.listFilter end,
        function(v) db.listFilter = v db.listInstance = "all" db.listBoss = "all" page = 1 end)
    showB:SetPoint("LEFT", showLabel, "RIGHT", 8, 0)

    local sortLabel = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sortLabel:SetPoint("LEFT", showB, "RIGHT", 20, 0)
    sortLabel:SetText("Sort")
    local sortB = AddDropdown(f, 150, function() return SORTS end,
        function() return db.listSort end, function(v) db.listSort = v page = 1 end)
    sortB:SetPoint("LEFT", sortLabel, "RIGHT", 8, 0)
    y = y - 32

    local function InstanceOptions()
        local seen, names = {}, {}
        for _, g in pairs(db.ghosts) do
            if g.instanceType == db.listFilter then
                local n = g.instance or "Unknown"
                if not seen[n] then seen[n] = true table.insert(names, n) end
            end
        end
        table.sort(names)
        local opts = { { value = "all", text = "All instances" } }
        for _, n in ipairs(names) do table.insert(opts, { value = n, text = n }) end
        return opts
    end

    local instLabel = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    instLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 20, y - 6)
    instLabel:SetText("Instance")
    local instB = AddDropdown(f, 190, InstanceOptions,
        function() return db.listInstance end,
        function(v) db.listInstance = v db.listBoss = "all" page = 1 end)
    instB:SetPoint("LEFT", instLabel, "RIGHT", 8, 0)

    -- Boss: the bosses you have ghosts for, within the chosen type/instance
    local function BossOptions()
        local seen, names = {}, {}
        for _, g in pairs(db.ghosts) do
            local inInst = db.listInstance == "all" or (g.instance or "Unknown") == db.listInstance
            if g.instanceType == db.listFilter and inInst and g.label and not seen[g.label] then
                seen[g.label] = true
                table.insert(names, g.label)
            end
        end
        table.sort(names)
        local opts = { { value = "all", text = "All bosses" } }
        for _, n in ipairs(names) do table.insert(opts, { value = n, text = n }) end
        return opts
    end

    local bossLabel = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    bossLabel:SetPoint("LEFT", instB, "RIGHT", 18, 0)
    bossLabel:SetText("Boss")
    local bossB = AddDropdown(f, 200, BossOptions,
        function() return db.listBoss end, function(v) db.listBoss = v page = 1 end)
    bossB:SetPoint("LEFT", bossLabel, "RIGHT", 8, 0)

    -- Both hidden while showing everything
    table.insert(refreshers, { Refresh = function()
        local active = db.listFilter ~= "all"
        instLabel:SetShown(active)
        instB:SetShown(active)
        bossLabel:SetShown(active)
        bossB:SetShown(active)
    end })
    f:HookScript("OnHide", function()
        if dropMenu then dropMenu:Hide() end
        if Share.win and Share.win.docked then Share.win:Hide() end -- it sits beside this window
    end)
    y = y - 32

    -- One row per ghost: name and details, a DPS bar (scaled to your best
    -- ghost) and a cooldown timeline with each cooldown's icon and time.
    -- Boss portraits: a model counts as loaded once the game reports a model
    -- file for it. Until then (or if it never loads) the skull stays visible.
    local function ModelReady(m)
        if not m.GetModelFileID then return false end
        local ok, fid = pcall(m.GetModelFileID, m)
        return ok and fid ~= nil and not IsSecret(fid) and fid ~= 0
    end
    local function ShowPortrait(r)
        r.badge:SetColorTexture(0.03, 0.03, 0.05, 1) -- dark backdrop behind the model
        pcall(function()
            r.model:SetPortraitZoom(1)
            r.model:SetCamDistanceScale(1)
            r.model:SetPosition(0, 0, 0)
        end)
    end

    local ROW_H, ROW_W = 96, GHOST_ROW_WIDTH
    local LEFT = 62 -- room for the badge on the left of each card
    local rowsUI = {}
    for i = 1, GHOST_ROWS do
        -- Card: dark panel with a gold tooltip-style border
        local r = CreateFrame("Frame", nil, f, "BackdropTemplate")
        r:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
        r:SetSize(ROW_W, ROW_H - 8)
        r:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8X8",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        r:SetBackdropColor(0.07, 0.06, 0.1, 0.9)
        r:SetBackdropBorderColor(CARD_BORDER[1], CARD_BORDER[2], CARD_BORDER[3], 0.9)

        -- Click the card for its damage by spell; the border lights up on
        -- hover and while its breakdown is open
        r:EnableMouse(true)
        r.Highlight = function(self, on)
            if on or (details and details:IsShown() and details.g == self.g) then
                self:SetBackdropBorderColor(BTN_BORDER_HOVER[1], BTN_BORDER_HOVER[2], BTN_BORDER_HOVER[3], 1)
                self:SetBackdropColor(0.11, 0.09, 0.14, 0.95)
            else
                self:SetBackdropBorderColor(CARD_BORDER[1], CARD_BORDER[2], CARD_BORDER[3], 0.9)
                self:SetBackdropColor(0.07, 0.06, 0.1, 0.9)
            end
        end
        r:SetScript("OnEnter", function(self)
            self:Highlight(true)
            GameTooltip:SetOwner(self, "ANCHOR_TOPLEFT")
            GameTooltip:SetText("Click for damage by spell")
            GameTooltip:Show()
        end)
        r:SetScript("OnLeave", function(self)
            self:Highlight(false)
            GameTooltip:Hide()
        end)
        r:SetScript("OnMouseUp", function(self, button)
            if button ~= "LeftButton" or not self.g then return end
            ShowDetails(f, self.g)
            for _, row in ipairs(rowsUI) do row:Highlight(row == self) end
        end)

        -- Badge: dungeon or raid icon in a gold frame, with the DPS rank
        r.badgeFrame = r:CreateTexture(nil, "BORDER")
        r.badgeFrame:SetSize(44, 44)
        r.badgeFrame:SetPoint("TOPLEFT", r, "TOPLEFT", 10, -10)
        r.badgeFrame:SetColorTexture(GOLD[1], GOLD[2], GOLD[3], 0.85)
        r.badge = r:CreateTexture(nil, "ARTWORK")
        r.badge:SetSize(40, 40)
        r.badge:SetPoint("CENTER", r.badgeFrame, "CENTER", 0, 0)
        r.badge:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        -- The boss's own 3D portrait, when the kill recorded which boss it was
        r.model = CreateFrame("PlayerModel", nil, r)
        r.model:SetSize(40, 40)
        r.model:SetPoint("CENTER", r.badgeFrame, "CENTER", 0, 0)
        r.model.row = r
        r.model:Hide()
        -- The game tells us when the model has really loaded; only then swap
        -- the skull for the portrait's dark backdrop
        r.model:SetScript("OnModelLoaded", function(self)
            if self.npcID then ShowPortrait(self.row) end
        end)
        r.rank = r:CreateFontString(nil, "OVERLAY")
        r.rank:SetFont(HEADING_FONT, 14, "OUTLINE")
        r.rank:SetPoint("TOP", r.badgeFrame, "BOTTOM", 0, -3)

        r.name = r:CreateFontString(nil, "OVERLAY")
        r.name:SetFont(HEADING_FONT, 16, "")
        r.name:SetTextColor(GOLD[1], GOLD[2], GOLD[3])
        r.name:SetShadowOffset(1, -1)
        r.name:SetPoint("TOPLEFT", r, "TOPLEFT", LEFT, -8)
        r.info = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        r.info:SetPoint("TOPRIGHT", r, "TOPRIGHT", -10, -10)
        -- A long boss name stops before the info line, ending in "..."
        r.name:SetPoint("RIGHT", r.info, "LEFT", -10, 0)
        r.name:SetJustifyH("LEFT")
        r.name:SetWordWrap(false)

        r.bar = CreateFrame("StatusBar", nil, r)
        r.bar:SetPoint("TOPLEFT", r, "TOPLEFT", LEFT, -28)
        r.bar:SetPoint("TOPRIGHT", r, "TOPRIGHT", -10, -28)
        r.bar:SetHeight(14)
        r.bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
        r.bar:SetStatusBarColor(0.75, 0.6, 1, 0.8)
        r.bar.bg = r.bar:CreateTexture(nil, "BACKGROUND")
        r.bar.bg:SetAllPoints(r.bar)
        r.bar.bg:SetColorTexture(1, 1, 1, 0.08)
        r.bar.text = r.bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        r.bar.text:SetPoint("LEFT", r.bar, "LEFT", 4, 0)

        -- Timeline: 0:00 on the left, the kill time on the right
        r.tl = CreateFrame("Frame", nil, r)
        r.tl:SetPoint("TOPLEFT", r, "TOPLEFT", LEFT + 8, -50)
        r.tl:SetPoint("TOPRIGHT", r, "TOPRIGHT", -18, -50)
        r.tl:SetHeight(20)
        r.tl.line = r.tl:CreateTexture(nil, "BORDER")
        r.tl.line:SetPoint("LEFT", r.tl, "LEFT", 0, 0)
        r.tl.line:SetPoint("RIGHT", r.tl, "RIGHT", 0, 0)
        r.tl.line:SetHeight(2)
        r.tl.line:SetColorTexture(1, 1, 1, 0.2)
        r.tl.startText = r.tl:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        r.tl.startText:SetPoint("TOPLEFT", r.tl, "BOTTOMLEFT", -6, 0)
        r.tl.startText:SetText("0:00")
        r.tl.endText = r.tl:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        r.tl.endText:SetPoint("TOPRIGHT", r.tl, "BOTTOMRIGHT", 6, 0)
        r.none = r.tl:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        r.none:SetPoint("CENTER", r.tl, "CENTER", 0, 6)
        r.none:SetText("no cooldowns recorded on this kill")
        r.icons = {}

        r:Hide()
        rowsUI[i] = r
        y = y - ROW_H
    end

    -- The breakdown panel; closing it un-highlights the cards
    details = details or BuildDetails(f)
    details:HookScript("OnHide", function()
        for _, row in ipairs(rowsUI) do row:Highlight(false) end
    end)

    local empty = f:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    empty:SetPoint("TOPLEFT", rowsUI[1], "TOPLEFT", 6, -8)
    empty:SetText("None yet - kill a dungeon or raid boss to set one.")

    local function CooldownIcon(r, n)
        local ic = r.icons[n]
        if ic then return ic end
        ic = CreateFrame("Button", nil, r.tl)
        ic:SetSize(18, 18)
        -- Gold frame behind trinket icons, so items stand out from spells
        ic.border = ic:CreateTexture(nil, "BACKGROUND")
        ic.border:SetPoint("TOPLEFT", ic, "TOPLEFT", -2, 2)
        ic.border:SetPoint("BOTTOMRIGHT", ic, "BOTTOMRIGHT", 2, -2)
        ic.border:SetColorTexture(1, 0.82, 0.2, 0.9)
        ic.tex = ic:CreateTexture(nil, "ARTWORK")
        ic.tex:SetAllPoints(ic)
        ic.tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        ic.time = ic:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        ic.time:SetPoint("TOP", ic, "BOTTOM", 0, -1)
        ic:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:SetText(CdName(self.cd))
            local kind = CdKindText(self.cd)
            GameTooltip:AddLine((kind and (kind .. " used at ") or "Used at ") .. Clock(self.cd.t), 1, 1, 1)
            GameTooltip:Show()
        end)
        ic:SetScript("OnLeave", function() GameTooltip:Hide() end)
        r.icons[n] = ic
        return ic
    end

    local ghostList = { Refresh = function()
        local list = SortedGhosts()
        -- Close the breakdown if its ghost was deleted or replaced
        if details:IsShown() then
            local still = false
            for _, g in pairs(db.ghosts) do if g == details.g then still = true end end
            if not still then details:Hide() end
        end
        local pages = math.max(1, math.ceil(#list / GHOST_ROWS))
        page = math.max(1, math.min(page, pages))
        pageText:SetText(pages > 1 and string.format("page %d / %d", page, pages) or "")
        prevB:SetShown(pages > 1 and page > 1)
        nextB:SetShown(pages > 1 and page < pages)
        empty:SetShown(#list == 0)
        if db.listFilter == "party" then
            empty:SetText("No dungeon ghosts yet.")
        elseif db.listFilter == "raid" then
            empty:SetText("No raid ghosts yet.")
        else
            empty:SetText("None yet - kill a dungeon or raid boss to set one.")
        end

        local maxDps = 0
        for _, e in ipairs(list) do maxDps = math.max(maxDps, e.g.dps or 0) end

        -- Rank of every ghost by DPS (across all ghosts, not just this page)
        local byDps = {}
        for key, g in pairs(db.ghosts) do table.insert(byDps, { key = key, dps = g.dps or 0 }) end
        table.sort(byDps, function(a, b) return a.dps > b.dps end)
        local rankOf = {}
        for i, e in ipairs(byDps) do rankOf[e.key] = i end

        for i = 1, GHOST_ROWS do
            local r = rowsUI[i]
            local e = list[(page - 1) * GHOST_ROWS + i]
            if not e then
                r:Hide()
            else
                local g = e.g
                r.g = g
                r:Highlight(false)
                r.name:SetText(g.label or e.key)
                if not g.npcID then
                    g.npcID = NpcIdFromJournal(g.label, g.instance) -- remembered from now on
                end
                -- Skull (or dragon) first; it stays if the model never loads,
                -- so a card is never an empty square
                r.badge:SetTexture(g.instanceType == "raid" and "Interface\\Icons\\INV_Misc_Head_Dragon_01"
                    or "Interface\\Icons\\INV_Misc_Bone_HumanSkull_01")
                if g.npcID then
                    local m, id = r.model, g.npcID
                    m.npcID = id
                    m:Show()
                    pcall(function()
                        m:ClearModel()
                        m:SetCreature(id)
                    end)
                    if ModelReady(m) then ShowPortrait(r) end
                    -- Not there yet: try once more in a second
                    m.token = (m.token or 0) + 1
                    local token = m.token
                    C_Timer.After(1, function()
                        if m.token ~= token or m.npcID ~= id then return end
                        if not ModelReady(m) then pcall(m.SetCreature, m, id) end
                        if ModelReady(m) then ShowPortrait(r) end
                    end)
                else
                    r.model.npcID = nil
                    r.model:Hide()
                end
                local rank = rankOf[e.key] or 0
                local rc = (rank == 1 and "|cffffd100") or (rank == 2 and "|cffd8d8e8")
                    or (rank == 3 and "|cffe0915a") or "|cff9d9d9d"
                r.rank:SetText(rc .. "#" .. rank .. "|r")
                local where = g.instance
                    or (g.instanceType == "raid" and "Raid")
                    or (g.instanceType == "party" and "Dungeon") or "?"
                -- When your latest kill didn't set the ghost, show both dates
                -- (saved data doesn't keep the two as one table, so compare times)
                local h = db.history[e.key]
                local last = h and h[1]
                local lastIsGhost = not last or (last.ts and last.ts == g.ts)
                    or (not last.ts and last.date == g.date)
                if lastIsGhost then
                    r.info:SetText(string.format("|cffb48cff%s|r  |cff888888-  kill time %s  -  %s|r",
                        where, Clock(g.duration or 0), g.date or "?"))
                else
                    local lastWhen = last.ts and date("%m-%d %H:%M", last.ts) or (last.date or "?"):sub(6)
                    r.info:SetText(string.format("|cffb48cff%s|r  |cff888888-  %s  -  set %s  -  last kill %s|r",
                        where, Clock(g.duration or 0), (g.date or "?"):sub(6), lastWhen))
                end
                r.bar:SetMinMaxValues(0, maxDps > 0 and maxDps or 1)
                r.bar:SetValue(g.dps or 0)
                r.bar.text:SetText(string.format("|cffffd100%s DPS|r  (%s damage)", Short(g.dps or 0), Short(g.total or 0)))
                r.tl.endText:SetText(Clock(g.duration or 0))

                local w = r.tl:GetWidth()
                if not w or w <= 0 then w = ROW_W - LEFT - 26 end
                local dur = math.max(g.duration or 1, 1)
                local n = 0
                -- Time labels need ~30px: skip one that would overlap the
                -- previous label or the 0:00 / end labels (hover still shows it)
                local LABEL_GAP = 30
                local lastLabel = 0 -- the 0:00 label
                for _, cd in ipairs(g.cds or {}) do
                    n = n + 1
                    local ic = CooldownIcon(r, n)
                    ic.cd = cd
                    ic.tex:SetTexture(CdIcon(cd))
                    local fr, fg, fb = CdFrameColor(cd)
                    if fr then ic.border:SetColorTexture(fr, fg, fb, 0.9) end
                    ic.border:SetShown(fr ~= nil)
                    local x = math.min(cd.t / dur, 1) * w
                    local fits = x - lastLabel >= LABEL_GAP and w - x >= LABEL_GAP
                    ic.time:SetText(Clock(cd.t))
                    ic.time:SetShown(fits)
                    if fits then lastLabel = x end
                    ic:ClearAllPoints()
                    ic:SetPoint("CENTER", r.tl, "LEFT", x, 0)
                    ic:Show()
                end
                for k = n + 1, #r.icons do r.icons[k]:Hide() end
                r.none:SetShown(n == 0)
                r:Show()
            end
        end
    end }
    table.insert(refreshers, ghostList)
    y = y - 8

    local del = AddButton(f, 170, "", function()
        if GetTime() < deleteArmedUntil then
            deleteArmedUntil = 0
            DeleteAllGhosts()
        else
            deleteArmedUntil = GetTime() + 5
        end
        RefreshConfig()
    end)
    del:SetPoint("TOPLEFT", f, "TOPLEFT", 16, y)
    del.Refresh = function(self)
        self:SetText(GetTime() < deleteArmedUntil and "Click again to delete" or "Delete all ghosts")
    end
    table.insert(refreshers, del)
    -- Put the label back if the second click never comes
    del:SetScript("OnUpdate", function(self)
        if deleteArmedUntil > 0 and GetTime() >= deleteArmedUntil then
            deleteArmedUntil = 0
            self:Refresh()
        end
    end)
    y = y - 30

    f:SetSize(CONFIG_WIDTH, -y + 16)
    f:SetScript("OnShow", RefreshConfig)
    f:Hide()
    return f
end

function ToggleConfig() -- assigns the local declared above the minimap button
    config = config or BuildConfig()
    if config:IsShown() then config:Hide() else config:Show() end
end

------------------------------------------------------------------------
-- Slash commands
------------------------------------------------------------------------

SLASH_DPSGHOST1 = "/ghost"
SLASH_DPSGHOST2 = "/dpsghost"
SlashCmdList["DPSGHOST"] = function(msg)
    if not db then return end
    local cmd = strlower(strtrim(msg or ""))
    if cmd == "" or cmd == "config" then
        ToggleConfig()
    elseif cmd == "test" then
        StartTest()
    elseif cmd == "standings" then
        ToggleStandings()
    elseif cmd == "unlock" then
        SetUnlocked(true)
    elseif cmd == "lock" then
        SetUnlocked(false)
    elseif cmd == "minimap" then
        db.minimap.hide = not db.minimap.hide
        UpdateMinimapButton()
        Print("minimap button " .. (db.minimap.hide and "hidden" or "shown"))
    elseif cmd == "sound" then
        db.sound = not db.sound
        Print("sound: " .. (db.sound and "on" or "off"))
    elseif cmd == "list" then
        local n = 0
        for key, g in pairs(db.ghosts) do
            n = n + 1
            Print(string.format("%s: %s DPS over %s (%s)", g.label or key, Short(g.dps), Clock(g.duration), g.date or "?"))
        end
        if n == 0 then Print("no ghosts yet - kill a dungeon or raid boss to set one") end
    elseif cmd == "probe" then
        Probe()
    elseif cmd == "reset" then
        Print("type /ghost reset confirm to delete ALL your ghosts on this character")
    elseif cmd == "reset confirm" then
        DeleteAllGhosts()
    else
        Print("/ghost - open settings (or left-click the minimap button)")
        Print("/ghost test - preview the race")
        Print("/ghost list - your best runs")
        Print("/ghost standings - best runs from your guild and groups")
        Print("/ghost unlock | lock - move the race bars")
        Print("/ghost sound - toggle the new-best sound")
        Print("/ghost minimap - show or hide the minimap button")
        Print("/ghost probe - check the damage meter API (for bug reports)")
        Print("/ghost reset - delete all ghosts")
    end
end
