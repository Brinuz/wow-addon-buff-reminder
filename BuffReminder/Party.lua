-- Party: icons beside each raid-style party frame for the buffs you can
-- give that member and it lacks (Mark of the Wild, Fortitude, the blessing
-- its class gets ...). Click one to cast it on them.
--
-- The icons are secure buttons on Blizzard's party frames, so they are only
-- laid out out of combat. In combat (and boss fights) the game hides other
-- players' auras: the icons stay as they were, and fade once their buff is
-- cast.
local _, ns = ...

local L = ns.L

-- The template's size; the icons are drawn smaller, to fit the frames.
local BUTTON_SIZE = 45
local ICON_MAX = 24
-- Gaps in the party frames' units: icon to frame, icon to icon.
local FRAME_GAP, ICON_GAP = 3, 2
-- How long after a click in combat its cast may succeed.
local CAST_WINDOW = 1
-- Faded while the member is out of the spell's range.
local OUT_OF_RANGE_ALPHA = 0.4
-- Classes without mana skip the buffs marked manaOnly.
local NO_MANA = {WARRIOR = true, ROGUE = true}

local pools = {}    -- [member frame] = its buttons
local pending       -- {button, time}: a click while auras are hidden, not yet cast

local function IsSecret(value)
	return issecretvalue and issecretvalue(value)
end

-- ---------------------------------------------------------------- buttons
BuffReminderPartyButtonMixin = {}

function BuffReminderPartyButtonMixin:OnLoad()
	-- Act on the press or the release, following "cast on key down".
	self:RegisterForClicks("AnyDown", "AnyUp")
end

function BuffReminderPartyButtonMixin:Init(buff, castID, unit)
	self.buff, self.castID, self.unit = buff, castID, unit
	self.Icon:SetTexture(C_Spell.GetSpellTexture(castID))
	self:SetAttribute("type1", "spell")
	self:SetAttribute("spell", C_Spell.GetSpellName(castID))
	self:SetAttribute("unit", unit)
end

function BuffReminderPartyButtonMixin:OnEnter()
	if self:GetAlpha() == 0 then return end
	GameTooltip:SetOwner(self, "ANCHOR_LEFT")
	GameTooltip:SetSpellByID(self.castID)
	local name = UnitName(self.unit)
	if name and not IsSecret(name) then
		GameTooltip_AddInstructionLine(GameTooltip, L.CLICK_TO_CAST_ON:format(name))
	else
		GameTooltip_AddInstructionLine(GameTooltip, L.CLICK_TO_CAST)
	end
	GameTooltip:Show()
end

-- Out of combat the member's aura update hides the icon; while auras are
-- hidden, the cast succeeding does (see Confirm).
function BuffReminderPartyButtonMixin:PostClick()
	if ns:AurasHidden() then
		pending = {button = self, time = GetTime()}
	end
end

-- Faded while out of range; full when the game won't say.
local function RangeAlpha(button)
	local inRange = C_Spell.IsSpellInRange(button:GetAttribute("spell"), button.unit)
	if IsSecret(inRange) or inRange ~= false then return 1 end
	return OUT_OF_RANGE_ALPHA
end

-- ---------------------------------------------------------------- watch
-- The party buffs your character can give, as switched on in the settings.
local function PartyBuffs()
	local list = {}
	for _, buff in ipairs(ns:PlayerBuffs()) do
		if buff.party ~= nil and ns.db.partyBuffs[buff.owner][buff.key] then
			table.insert(list, buff)
		end
	end
	return list
end

-- The spell to cast on `unit` for this buff (rank 1, known), and the names
-- that count as it on them; nil when the member doesn't get it.
local function SpellFor(buff, unit)
	local class = select(2, UnitClass(unit))
	if buff.byClass then
		local spellID = ns.db.blessings[class]
		local i = spellID and tIndexOf(buff.spells, spellID)
		if not (i and ns.IsSpellKnown(spellID)) then return nil end
		local names = {C_Spell.GetSpellName(spellID)}
		local group = buff.also and buff.also[i]
		if group then table.insert(names, C_Spell.GetSpellName(group)) end
		return spellID, names
	end
	if buff.manaOnly and NO_MANA[class] then return nil end
	for _, spellID in ipairs(buff.spells) do
		if ns.IsSpellKnown(spellID) then
			return spellID, ns:BuffSpellNames(buff)
		end
	end
end

-- Whether any of these is on the unit; nil when the game won't say.
local function HasAny(unit, names)
	for _, name in ipairs(names) do
		local ok, aura = pcall(C_UnitAuras.GetAuraDataBySpellName, unit, name, "HELPFUL")
		if not ok or IsSecret(aura) then return nil end
		if aura then return true end
	end
	return false
end

-- A member who can be buffed: there, online, alive and near enough for the
-- game to report their auras.
local function CanBuff(unit)
	return UnitExists(unit) and UnitIsConnected(unit) and not UnitIsDeadOrGhost(unit) and UnitIsVisible(unit)
end

-- The buffs `unit` lacks, as {buff, castID} entries, into `into`.
local function Missing(unit, buffs, into)
	wipe(into)
	if not (unit and unit:match("^party%d$") and CanBuff(unit)) then return into end
	for _, buff in ipairs(buffs) do
		local castID, names = SpellFor(buff, unit)
		if castID and HasAny(unit, names) == false then
			table.insert(into, {buff = buff, castID = castID})
		end
	end
	return into
end

-- Preview: every party buff switched on, on every member frame that shows
-- (Edit Mode shows them without a party, as you), known or not. Blessings
-- show the one the member's class gets.
local function PreviewList(unit, buffs, into)
	wipe(into)
	if not (unit and UnitExists(unit)) then return into end
	local class = select(2, UnitClass(unit))
	for _, buff in ipairs(buffs) do
		local castID = SpellFor(buff, unit)
		if not castID and buff.byClass then
			local chosen = ns.db.blessings[class]
			castID = chosen ~= 0 and (chosen or buff.spells[1]) or nil
		elseif not castID then
			castID = buff.spells[1]
		end
		if castID then
			table.insert(into, {buff = buff, castID = castID})
		end
	end
	return into
end

-- ---------------------------------------------------------------- layout
-- Blizzard's raid-style party frames, while they show (not in a raid).
local function MemberFrames()
	local party = CompactPartyFrame
	if not party or IsInRaid() or not party:IsShown() then return nil end
	return party.memberUnitFrames
end

-- Beside the frame: to the left, going left, or above it, going right,
-- when the frames sit side by side.
local function Place(frame, unit, list)
	local pool = pools[frame]
	if not pool then
		pool = {}
		pools[frame] = pool
	end
	local size = math.min(frame:GetHeight() - 4, ICON_MAX)
	if #list > 0 and size > 8 then
		local scale = size / BUTTON_SIZE
		local horizontal = EditModeManagerFrame:ShouldRaidFrameUseHorizontalRaidGroups(frame.groupType)
		for i, entry in ipairs(list) do
			local button = pool[i]
			if not button then
				button = CreateFrame("Button", nil, frame, "BuffReminderPartyButtonTemplate")
				pool[i] = button
			end
			-- Offsets are in the button's own (scaled) units.
			button:SetScale(scale)
			button:ClearAllPoints()
			if i == 1 and horizontal then
				button:SetPoint("BOTTOMLEFT", frame, "TOPLEFT", 0, FRAME_GAP / scale)
			elseif i == 1 then
				button:SetPoint("RIGHT", frame, "LEFT", -FRAME_GAP / scale, 0)
			elseif horizontal then
				button:SetPoint("LEFT", pool[i - 1], "RIGHT", ICON_GAP / scale, 0)
			else
				button:SetPoint("RIGHT", pool[i - 1], "LEFT", -ICON_GAP / scale, 0)
			end
			button:Init(entry.buff, entry.castID, unit)
			button:SetAlpha(RangeAlpha(button))
			button:Show()
		end
	else
		list = {}
	end
	for i = #list + 1, #pool do
		pool[i]:Hide()
	end
end

local function HideAll()
	for _, pool in pairs(pools) do
		for _, button in ipairs(pool) do button:Hide() end
	end
end

local hookedLayout = false
local QueueUpdate

-- Rebuilt out of combat, while the game shows auras; otherwise the icons
-- stay as they are.
local missing = {}
local function Update()
	if not ns.db or InCombatLockdown() then return end
	-- Edit Mode resizes and rearranges the frames.
	if CompactPartyFrame and not hookedLayout then
		hooksecurefunc(CompactPartyFrame, "updateLayoutFunc", function() QueueUpdate() end)
		hookedLayout = true
	end
	local frames = ns.db.party and MemberFrames()
	if not frames then
		HideAll()
		return
	end
	local buffs = PartyBuffs()
	if ns.preview then
		for _, frame in ipairs(frames) do
			Place(frame, frame.unit, frame:IsShown() and PreviewList(frame.unit, buffs, missing) or wipe(missing))
		end
		return
	end
	if ns:AurasHidden() then return end
	for _, frame in ipairs(frames) do
		Place(frame, frame.unit, Missing(frame.unit, buffs, missing))
	end
end

-- Whether the preview has frames to show on.
function ns:PartyFramesShown()
	return MemberFrames() ~= nil
end

local queued = false
local function RunUpdate()
	queued = false
	Update()
end

function QueueUpdate()
	if not queued then
		queued = true
		C_Timer.After(0, RunUpdate)
	end
end
ns.QueuePartyUpdate = QueueUpdate

-- A click while auras were hidden: its cast went through, so the icon goes.
-- In combat the cast spell can be secret; then the click is trusted.
local function Confirm(spellID)
	local click = pending
	pending = nil
	if not click or GetTime() - click.time > CAST_WINDOW then return end
	if not IsSecret(spellID) and C_Spell.GetSpellName(spellID) ~= click.button:GetAttribute("spell") then return end
	click.button:SetAlpha(0)
end

-- ---------------------------------------------------------------- events
local events = CreateFrame("Frame")
for _, event in ipairs({"GROUP_ROSTER_UPDATE", "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_ENABLED",
	"ADDON_RESTRICTION_STATE_CHANGED", "SPELLS_CHANGED", "UNIT_AURA", "UNIT_CONNECTION"}) do
	events:RegisterEvent(event)
end
events:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
events:RegisterUnitEvent("UNIT_SPELLCAST_FAILED", "player")
events:SetScript("OnEvent", function(_, event, unit, _, spellID)
	if event == "UNIT_SPELLCAST_SUCCEEDED" then
		if pending then Confirm(spellID) end
	elseif event == "UNIT_SPELLCAST_FAILED" then
		pending = nil
	elseif event == "UNIT_AURA" or event == "UNIT_CONNECTION" then
		if not IsSecret(unit) and type(unit) == "string" and unit:match("^party%d$") then QueueUpdate() end
	else
		QueueUpdate()
	end
end)

-- The party frames change members (the sort, someone joining).
hooksecurefunc("CompactUnitFrame_SetUnit", function(frame)
	if CompactPartyFrame and frame:GetParent() == CompactPartyFrame then QueueUpdate() end
end)

-- Range, death and resurrection have no event of their own: look again
-- every second while in a party (or previewing), out of combat.
C_Timer.NewTicker(1, function()
	if (ns.preview or IsInGroup() and not IsInRaid()) and not InCombatLockdown() then QueueUpdate() end
end)

function ns:DebugParty()
	local frames = MemberFrames()
	print(("  party frames: %s, setting %s, auras hidden %s"):format(frames and "shown" or "not shown",
		tostring(ns.db.party), tostring(ns:AurasHidden())))
	if not frames then return end
	local buffs = PartyBuffs()
	for _, frame in ipairs(frames) do
		local unit = frame.unit
		if unit and unit:match("^party%d$") and UnitExists(unit) then
			local names = {}
			for _, entry in ipairs(Missing(unit, buffs, {})) do
				table.insert(names, C_Spell.GetSpellName(entry.castID) or entry.castID)
			end
			print(("  %s (%s): %s"):format(UnitName(unit) or unit, select(2, UnitClass(unit)) or "?",
				CanBuff(unit) and (#names > 0 and table.concat(names, ", ") or "nothing missing") or "can't buff"))
		end
	end
end
