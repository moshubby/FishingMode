-- FishingMode: /fishingmode toggles fishing mode.
-- In fishing mode one key does everything:
--   not fishing  -> casts Fishing
--   bobber out   -> interacts with the bobber (soft-target interact, no hovering needed)
--   loot window  -> everything is looted automatically
--   loot left    -> asks before casting again (e.g. when your bags are full)
--   clam/chest   -> opens it first, if that option is on (WoW only lets addons
--                   open bag items on a key press, so it can't happen by itself)
-- Sound is adjusted while fishing so the bobber splash stands out.

local ADDON = ...

-- Modern API with fallbacks to the old globals
local GetSpellName   = (C_Spell and C_Spell.GetSpellName) or function(id) return (GetSpellInfo(id)) end
local GetNumSlots    = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
local GetBagItemLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
local GetItemInstant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
local EquipItem      = (C_Item and C_Item.EquipItemByName) or EquipItemByName

local FISHING = GetSpellName(7620) or "Fishing"

-- Sound channels we control while fishing (the splash is an SFX sound)
local SOUNDS = {
    { key = "master",   cvar = "Sound_MasterVolume",   label = "Master",   default = 1.0 },
    { key = "sfx",      cvar = "Sound_SFXVolume",      label = "Effects (splash)", default = 1.0 },
    { key = "music",    cvar = "Sound_MusicVolume",    label = "Music",    default = 0.0 },
    { key = "ambience", cvar = "Sound_AmbienceVolume", label = "Ambience", default = 0.0 },
    { key = "dialog",   cvar = "Sound_DialogVolume",   label = "Dialog",   default = 0.0 },
}

local active = false
local savedMain, savedOff   -- weapons we swapped out
local savedCVars = {}       -- cvar -> value to restore on exit

local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ccffFishingMode:|r " .. msg)
end

-- Secure button that casts Fishing (casting needs a secure button + key press)
local castButton = CreateFrame("Button", "FishingModeCastButton", UIParent, "SecureActionButtonTemplate")
castButton:SetAttribute("type", "spell")
castButton:SetAttribute("spell", FISHING)
castButton:RegisterForClicks(GetCVarBool("ActionButtonUseKeyDown") and "AnyDown" or "AnyUp")

-- Frame that owns our temporary key bindings
local owner = CreateFrame("Frame")

---------------------------------------------------------------------------
-- CVar save / restore
---------------------------------------------------------------------------
local function SetTempCVar(cvar, value)
    if savedCVars[cvar] == nil then savedCVars[cvar] = GetCVar(cvar) end
    SetCVar(cvar, value)
end

local function RestoreCVars()
    for cvar, value in pairs(savedCVars) do SetCVar(cvar, value) end
    wipe(savedCVars)
end

local function ApplySound()
    if not active or not FishingModeDB.soundEnabled then return end
    for _, s in ipairs(SOUNDS) do
        SetTempCVar(s.cvar, FishingModeDB.sound[s.key])
    end
end

local function RestoreSound()
    for _, s in ipairs(SOUNDS) do
        if savedCVars[s.cvar] ~= nil then
            SetCVar(s.cvar, savedCVars[s.cvar])
            savedCVars[s.cvar] = nil
        end
    end
end

---------------------------------------------------------------------------
-- "There's still loot" prompt
---------------------------------------------------------------------------
local LOOT_GRACE = 0.7      -- seconds auto-loot gets to empty the window before we ask
local fishing = false       -- bobber is out
local lootOpenedAt          -- GetTime() when fishing loot opened, nil when there is none
local lootPrompt

-- Built by hand because "Fish again" has to be a secure button to be allowed to cast
local function CreateLootPrompt()
    local f = CreateFrame("Frame", "FishingModeLootPrompt", UIParent, "BackdropTemplate")
    f:SetSize(320, 110)
    f:SetPoint("TOP", 0, -180)
    f:SetFrameStrata("DIALOG")
    f:EnableMouse(true)
    f:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 14,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    f:SetBackdropColor(0.06, 0.05, 0.04, 0.95)
    f:SetBackdropBorderColor(0.6, 0.5, 0.35)

    local text = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    text:SetPoint("TOP", 0, -18)
    text:SetWidth(290)
    text:SetText("There's still loot from your last catch.\nFish again and leave it behind?")

    local again = CreateFrame("Button", nil, f, "SecureActionButtonTemplate, UIPanelButtonTemplate")
    again:SetSize(130, 24)
    again:SetPoint("BOTTOMLEFT", 20, 16)
    again:SetText("Fish again")
    again:SetAttribute("type", "spell")
    again:SetAttribute("spell", FISHING)
    again:RegisterForClicks(GetCVarBool("ActionButtonUseKeyDown") and "AnyDown" or "AnyUp")

    local keep = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    keep:SetSize(130, 24)
    keep:SetPoint("BOTTOMRIGHT", -20, 16)
    keep:SetText("Keep looting")
    keep:SetScript("OnClick", function() f:Hide() end)

    f:Hide()
    return f
end

local function HideLootPrompt()
    -- holds a secure button, so it can't be hidden in combat (Exit hides it just before)
    if lootPrompt and lootPrompt:IsShown() and not InCombatLockdown() then lootPrompt:Hide() end
end

local function HasLootLeft()
    for i = 1, GetNumLootItems() do
        if LootSlotHasItem(i) then return true end
    end
    return false
end

---------------------------------------------------------------------------
-- Key handling
---------------------------------------------------------------------------
-- Openable fished items: clams (by name) and chests. Chests count if they are
-- in this list or were ever fished up (they're in the stats).
local FISHED_CHESTS = {
    [6351] = true,  -- Dented Crate
    [6352] = true,  -- Waterlogged Crate
    [6353] = true,  -- Small Chest
    [21113] = true, -- Watertight Trunk
    [21150] = true, -- Iron Bound Trunk
    [21228] = true, -- Mithril Bound Trunk
}
local GetBagItemInfo = C_Container and C_Container.GetContainerItemInfo
local openedItemAt -- GetTime() when the key last opened a clam/chest

local function WasFished(itemID)
    if FISHED_CHESTS[itemID] then return true end
    for _, loc in pairs(FishingModeDB.stats) do
        for _, src in pairs(loc) do
            if src.items[itemID] then return true end
        end
    end
    return false
end

-- Locked chests need lockpicking or a key, so leave those alone
local function IsLockedItem(bag, slot)
    local data = C_TooltipInfo and C_TooltipInfo.GetBagItem and C_TooltipInfo.GetBagItem(bag, slot)
    for _, line in ipairs(data and data.lines or {}) do
        if line.leftText == LOCKED then return true end
    end
    return false
end

-- "bag slot" of the first clam or chest to open, or nil
local function FindItemToOpen()
    if not GetBagItemInfo or not (FishingModeDB.openClams or FishingModeDB.openChests) then return end
    for bag = 0, 4 do
        for slot = 1, (GetNumSlots(bag) or 0) do
            local info = GetBagItemInfo(bag, slot)
            if info and info.hasLoot and not info.isLocked then
                local isClam = (info.itemName or ""):find("Clam") ~= nil
                local wanted
                if isClam then
                    wanted = FishingModeDB.openClams
                else
                    wanted = FishingModeDB.openChests and WasFished(info.itemID)
                end
                if wanted and not IsLockedItem(bag, slot) then return bag .. " " .. slot end
            end
        end
    end
end

castButton:HookScript("PreClick", function(self)
    if self:GetAttribute("type") == "item" then openedItemAt = GetTime() end
end)

-- Casts, or asks first while there is still fishing loot open,
-- or opens a clam/chest first when there is one
local function BindCast()
    if InCombatLockdown() then return end
    local item = FindItemToOpen()
    if item then
        castButton:SetAttribute("type", "item")
        castButton:SetAttribute("item", item)
    else
        castButton:SetAttribute("type", "spell")
        castButton:SetAttribute("item", nil)
    end
    ClearOverrideBindings(owner)
    local button = (lootOpenedAt and FishingModeDB.lootWarning) and "FishingModeAskButton" or "FishingModeCastButton"
    SetOverrideBindingClick(owner, true, FishingModeDB.key, button, "LeftButton")
end

local function AskAboutLoot()
    if not active or not lootOpenedAt or not FishingModeDB.lootWarning or InCombatLockdown() then return end
    local wait = lootOpenedAt + LOOT_GRACE - GetTime()
    if wait > 0 then -- auto-loot may still be working; look again in a moment
        C_Timer.After(wait + 0.05, AskAboutLoot)
    elseif HasLootLeft() then
        lootPrompt = lootPrompt or CreateLootPrompt()
        lootPrompt:Show()
    else
        lootOpenedAt = nil
        BindCast()
    end
end

local askButton = CreateFrame("Button", "FishingModeAskButton", UIParent)
askButton:RegisterForClicks("AnyDown")
askButton:SetScript("OnClick", AskAboutLoot)

local function BindInteract()
    if InCombatLockdown() then return end
    ClearOverrideBindings(owner)
    SetOverrideBinding(owner, true, FishingModeDB.key, "INTERACTTARGET")
end

local function Unbind()
    if InCombatLockdown() then return end
    ClearOverrideBindings(owner)
end

local function SetKey(key)
    FishingModeDB.key = key
    Print("Key set to " .. key)
    if active then BindCast() end
end

---------------------------------------------------------------------------
-- Gear swapping
---------------------------------------------------------------------------
local function IsFishingPole(link)
    if not link then return false end
    local _, _, _, _, _, classID, subclassID = GetItemInstant(link)
    return classID == 2 and subclassID == 20 -- Weapon / Fishing Pole
end

local function FindPoleInBags()
    for bag = 0, 4 do
        for slot = 1, (GetNumSlots(bag) or 0) do
            local link = GetBagItemLink(bag, slot)
            if IsFishingPole(link) then return link end
        end
    end
end

local function EquipPole()
    local main = GetInventoryItemLink("player", 16)
    if IsFishingPole(main) then return true end -- already holding one

    local pole = FindPoleInBags()
    if not pole then
        Print("No fishing pole found in your bags.")
        return false
    end
    savedMain = main
    savedOff = GetInventoryItemLink("player", 17)
    EquipItem(pole)
    return true
end

-- Swapping back can fail (still channeling, item locked, combat starting),
-- so we keep retrying every half second until both weapons are on.
local restoreTicker

local function IsEquipped(link, slot)
    return not link or GetInventoryItemID("player", slot) == GetItemInstant(link)
end

local function StopRestore()
    if restoreTicker then restoreTicker:Cancel() end
    restoreTicker = nil
end

local function TryRestoreStep()
    if IsEquipped(savedMain, 16) and IsEquipped(savedOff, 17) then
        savedMain, savedOff = nil, nil
        StopRestore()
        return
    end
    if CursorHasItem() or UnitIsDeadOrGhost("player") then return end
    -- one slot at a time: the main hand swap has to land before the off hand
    if not IsEquipped(savedMain, 16) then
        EquipItem(savedMain, 16)
    else
        EquipItem(savedOff, 17)
    end
end

local function RestoreWeapons()
    if not savedMain and not savedOff then return end
    StopRestore()
    local tries = 0
    TryRestoreStep()
    if not savedMain and not savedOff then return end
    restoreTicker = C_Timer.NewTicker(0.5, function()
        if UnitIsDeadOrGhost("player") then return end -- can't swap gear; wait for the resurrection
        tries = tries + 1
        -- keep trying all through combat; give up 15s after it's over
        if tries > 30 and not UnitAffectingCombat("player") then
            StopRestore()
            Print("Couldn't put your weapons back on - please equip them manually.")
            return
        end
        TryRestoreStep()
    end)
end

---------------------------------------------------------------------------
-- Mode on/off
---------------------------------------------------------------------------
local function Enter()
    if UnitIsDeadOrGhost("player") then Print("You can't fish when dead!") return end
    if InCombatLockdown() then Print("Can't enter fishing mode in combat.") return end
    StopRestore() -- a pending swap-back would fight the pole
    if not EquipPole() then return end
    active = true

    SetTempCVar("SoftTargetInteract", 3) -- let the Interact key grab the bobber
    ApplySound()

    BindCast()
    Print("ON - press [" .. FishingModeDB.key .. "] to cast, again to reel in.")
end

local function Exit(reason)
    active = false
    fishing = false
    HideLootPrompt()
    RestoreCVars()
    Unbind()
    RestoreWeapons()
    Print("OFF" .. (reason and (" - " .. reason) or ""))
end

---------------------------------------------------------------------------
-- Options window
---------------------------------------------------------------------------
local options

local MOUSE_KEYS = { MiddleButton = "BUTTON3", Button4 = "BUTTON4", Button5 = "BUTTON5" }
local IGNORED_KEYS = { LSHIFT = true, RSHIFT = true, LCTRL = true, RCTRL = true, LALT = true, RALT = true, UNKNOWN = true }

local function ModPrefix()
    local p = ""
    if IsAltKeyDown() then p = p .. "ALT-" end
    if IsControlKeyDown() then p = p .. "CTRL-" end
    if IsShiftKeyDown() then p = p .. "SHIFT-" end
    return p
end

local function CreateSlider(parent, s, y)
    local label = parent:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    label:SetPoint("TOPLEFT", 20, y)

    local slider = CreateFrame("Slider", nil, parent, "BackdropTemplate")
    slider:SetPoint("TOPLEFT", 20, y - 18)
    slider:SetSize(240, 16)
    slider:SetOrientation("HORIZONTAL")
    slider:SetMinMaxValues(0, 1)
    slider:SetValueStep(0.05)
    slider:SetObeyStepOnDrag(true)
    slider:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
    slider:SetBackdrop({
        bgFile = "Interface\\Buttons\\UI-SliderBar-Background",
        edgeFile = "Interface\\Buttons\\UI-SliderBar-Border",
        tile = true, tileSize = 8, edgeSize = 8,
        insets = { left = 3, right = 3, top = 6, bottom = 6 },
    })

    local function UpdateLabel(v)
        label:SetText(("%s: %d%%"):format(s.label, math.floor(v * 100 + 0.5)))
    end

    slider:SetScript("OnValueChanged", function(self, value)
        FishingModeDB.sound[s.key] = value
        UpdateLabel(value)
        ApplySound()
    end)

    slider.Refresh = function()
        slider:SetValue(FishingModeDB.sound[s.key])
        UpdateLabel(FishingModeDB.sound[s.key])
    end
    return slider
end

-- Puts the settings controls (key, sound) into a frame. Used twice: in the
-- FishingMode window's Settings tab and in Esc > Options > AddOns.
-- top = y offset where the controls start. The sound controls can go into a
-- different frame (sp, at y offset st); by default they follow the key button.
-- A "click, then press a key" button. getText() gives the label to show,
-- onKey(key) is called with the pressed key. If onClear is given,
-- right-clicking the button calls it (used to unbind).
local function CreateKeyCapture(parent, x, y, labelText, getText, onKey, onClear)
    local label = parent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    label:SetPoint("TOPLEFT", x, y)
    label:SetText(labelText)

    local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    button:SetPoint("TOPLEFT", x, y - 18)
    button:SetSize(170, 24)
    button:RegisterForClicks("AnyUp")

    local listening = false
    function button:Refresh()
        if FishingModeDB then
            self:SetText(listening and "Press a key..." or getText())
        end
    end
    local function StopListening()
        listening = false
        button:EnableKeyboard(false)
        button:Refresh()
    end

    button:SetScript("OnClick", function(self, mouse)
        if listening then
            -- clicking with a mouse button while listening binds that button
            if mouse ~= "LeftButton" and mouse ~= "RightButton" then
                onKey(ModPrefix() .. (MOUSE_KEYS[mouse] or mouse:upper()))
            end
            StopListening()
            return
        end
        if mouse == "RightButton" and onClear then
            onClear()
            self:Refresh()
            return
        end
        listening = true
        self:EnableKeyboard(true)
        self:SetPropagateKeyboardInput(false)
        self:Refresh()
    end)
    button:SetScript("OnKeyDown", function(self, key)
        if not listening then -- never swallow keys unless we asked for one
            self:SetPropagateKeyboardInput(true)
            return
        end
        if IGNORED_KEYS[key] then return end
        if key ~= "ESCAPE" then onKey(ModPrefix() .. key) end
        StopListening()
    end)
    -- setting an OnKeyDown script turns keyboard input on; switch it back off
    button:EnableKeyboard(false)
    button:SetScript("OnHide", StopListening)
    return button
end

-- The game key binding that turns fishing mode on/off (see Bindings.xml).
-- Stored in WoW's own key bindings, so it also shows in Esc > Key Bindings.
local TOGGLE_BINDING = "FISHINGMODE_TOGGLE"

local function GetToggleKeyText()
    return GetBindingKey(TOGGLE_BINDING) or "Not bound"
end

local function SetToggleKey(key)
    if InCombatLockdown() then Print("Can't change key bindings in combat.") return end
    local k1, k2 = GetBindingKey(TOGGLE_BINDING)
    if k1 then SetBinding(k1) end
    if k2 then SetBinding(k2) end
    if key then SetBinding(key, TOGGLE_BINDING) end
    SaveBindings(GetCurrentBindingSet())
    Print(key and ("Fishing mode on/off key set to " .. key) or "Fishing mode on/off key removed.")
end

local SetMinimapShown -- defined with the minimap button further down

local function BuildSettings(f, top, sp, st)
    sp, st = sp or f, st or (top - 174)

    local keyButton = CreateKeyCapture(f, 20, top, "Fishing key",
        function() return FishingModeDB.key end, SetKey)
    local toggleButton = CreateKeyCapture(f, 200, top, "Fishing mode on/off key",
        GetToggleKeyText, SetToggleKey, function() SetToggleKey(nil) end)
    toggleButton:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Fishing mode on/off key")
        GameTooltip:AddLine("Left-click, then press a key to bind it.", 1, 1, 1)
        GameTooltip:AddLine("Right-click to unbind.", 1, 1, 1)
        GameTooltip:Show()
    end)
    toggleButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

    -- Minimap button toggle
    local mmCheck = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
    mmCheck:SetPoint("TOPLEFT", 16, top - 50)
    local mmText = mmCheck.text or mmCheck.Text or f:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    mmText:ClearAllPoints()
    mmText:SetPoint("LEFT", mmCheck, "RIGHT", 2, 0)
    mmText:SetText("Show minimap button")
    mmCheck:SetScript("OnClick", function(self)
        SetMinimapShown(self:GetChecked() and true or false)
    end)

    -- Leftover loot warning toggle
    local lootCheck = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
    lootCheck:SetPoint("TOPLEFT", 16, top - 80)
    local lootText = lootCheck.text or lootCheck.Text or f:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    lootText:ClearAllPoints()
    lootText:SetPoint("LEFT", lootCheck, "RIGHT", 2, 0)
    lootText:SetText("Warn before casting if there's loot left")
    lootCheck:SetScript("OnClick", function(self)
        FishingModeDB.lootWarning = self:GetChecked() and true or false
        if not FishingModeDB.lootWarning then HideLootPrompt() end
        if active and not fishing then BindCast() end -- apply to loot that's open right now
    end)

    -- Open clams / chests toggles
    local function AddOpenCheck(y, label, field)
        local c = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
        c:SetPoint("TOPLEFT", 16, y)
        local t = c.text or c.Text or f:CreateFontString(nil, "ARTWORK", "GameFontNormal")
        t:ClearAllPoints()
        t:SetPoint("LEFT", c, "RIGHT", 2, 0)
        t:SetText(label)
        c:SetScript("OnClick", function(self)
            FishingModeDB[field] = self:GetChecked() and true or false
            if active and not fishing then BindCast() end
        end)
        c:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(label)
            GameTooltip:AddLine("Your fishing key opens it before the next cast.", 1, 1, 1, true)
            GameTooltip:Show()
        end)
        c:SetScript("OnLeave", function() GameTooltip:Hide() end)
        return c
    end
    local clamCheck = AddOpenCheck(top - 110, "Open clams", "openClams")
    local chestCheck = AddOpenCheck(top - 140, "Open fished-up chests", "openChests")

    -- Sound toggle
    local check = CreateFrame("CheckButton", nil, sp, "UICheckButtonTemplate")
    check:SetPoint("TOPLEFT", 16, st)
    local checkText = check.text or check.Text or sp:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    checkText:ClearAllPoints()
    checkText:SetPoint("LEFT", check, "RIGHT", 2, 0)
    checkText:SetText("Change sound while fishing")
    check:SetScript("OnClick", function(self)
        FishingModeDB.soundEnabled = self:GetChecked() and true or false
        if active then
            if FishingModeDB.soundEnabled then ApplySound() else RestoreSound() end
        end
    end)

    -- Volume sliders
    local sliders = {}
    for i, s in ipairs(SOUNDS) do
        sliders[i] = CreateSlider(sp, s, st - 38 - (i - 1) * 50)
    end

    f:SetScript("OnShow", function()
        keyButton:Refresh()
        toggleButton:Refresh()
        mmCheck:SetChecked(FishingModeDB.minimapShown)
        lootCheck:SetChecked(FishingModeDB.lootWarning)
        clamCheck:SetChecked(FishingModeDB.openClams)
        chestCheck:SetChecked(FishingModeDB.openChests)
        check:SetChecked(FishingModeDB.soundEnabled)
        for _, sl in ipairs(sliders) do sl.Refresh() end
    end)
end

-- The panel under Esc > Options > AddOns > FishingMode
local function CreateOptions()
    local f = CreateFrame("Frame")
    f:Hide() -- the options menu shows it; a visible panel would eat key presses
    f.name = "FishingMode"

    local title = f:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText("FishingMode")
    BuildSettings(f, -50)

    -- Register in the game's AddOns options (new Settings API, or the old one)
    if Settings and Settings.RegisterCanvasLayoutCategory then
        local category = Settings.RegisterCanvasLayoutCategory(f, f.name)
        Settings.RegisterAddOnCategory(category)
        f.categoryID = category:GetID()
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(f)
    end
    return f
end

options = CreateOptions()

---------------------------------------------------------------------------
-- Stats: what you caught, per location and per source (open water / pools)
-- FishingModeDB.stats[location][source] = { catches = n, items = { [itemID] = { count, link } } }
---------------------------------------------------------------------------
local BOBBER_ID = 35591   -- "Fishing Bobber" game object: loot from open water
local OPEN_WATER = "Open water"
-- Pool/wreck object ID = name (checked on wowhead.com/classic/object=ID).
-- Unknown ones show as "Fishing pool #ID".
local POOL_NAMES = {
    [180582] = "Oily Blackmouth School",
    [180655] = "Floating Debris",
    [180656] = "Sagefish School",
    [180657] = "Firefin Snapper School",
    [180658] = "School of Deviate Fish",
    [180661] = "Oil Spill",
    [180662] = "Floating Wreckage",
    [180663] = "Sagefish School",
    [180664] = "Oily Blackmouth School",
    [180682] = "Oily Blackmouth School",
    [180683] = "Firefin Snapper School",
    [180684] = "Greater Sagefish School",
    [180685] = "Floating Wreckage",
    [180712] = "Stonescale Eel Swarm",
    [180750] = "Oily Blackmouth School",
    [180751] = "Floating Wreckage",
    [180752] = "Firefin Snapper School",
    [180753] = "Patch of Elemental Water",
    [180900] = "Oily Blackmouth School",
    [180901] = "Floating Wreckage",
    [180902] = "Firefin Snapper School",
}

local lootRecorded = false -- LOOT_READY can fire more than once per loot window

local function GetLocation()
    local zone = GetRealZoneText() or "Unknown"
    local sub = GetSubZoneText()
    if sub and sub ~= "" and sub ~= zone then return zone .. " - " .. sub end
    return zone
end

-- The game reports the bobber as the loot source even in a pool, so we remember
-- the pool the mouse was last over (its name is in the tooltip) and credit
-- catches to it while that was recent.
local POOL_MEMORY = 45 -- seconds; a cast can last up to 30
local poolName, poolSeenAt

local KNOWN_POOLS = {}
for _, name in pairs(POOL_NAMES) do KNOWN_POOLS[name] = true end

-- Also matches pools that aren't in the list, by how pools are named in English
local function IsPoolName(name)
    return KNOWN_POOLS[name] or name:find(" School$") or name:find("^School of ")
        or name:find("Wreckage$") or name:find(" Debris$") or name:find(" Swarm$")
end

local function GetRecentPool()
    return poolSeenAt and GetTime() - poolSeenAt <= POOL_MEMORY and poolName or nil
end

local function LookForPool()
    if InCombatLockdown() or not GameTooltip:IsShown() or UnitExists("mouseover") then return end
    if GameTooltip:GetOwner() == Minimap then return end -- a dot on the minimap isn't where you're casting
    local name = GameTooltipTextLeft1 and GameTooltipTextLeft1:GetText()
    if not name or (issecretvalue and issecretvalue(name)) then return end
    name = name:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    if not IsPoolName(name) then return end
    if active and GetRecentPool() ~= name then
        Print("Pool found: " .. name .. ". Catches now count for it while your mouse is on it.")
    end
    poolName, poolSeenAt = name, GetTime()
end
C_Timer.NewTicker(0.2, LookForPool)

-- Where did this loot come from? The pool under the mouse, else the loot source
-- GUID in case it does name a pool, else open water.
local function GetLootSourceName()
    local pool = GetRecentPool()
    if pool then return pool end
    local guid = GetLootSourceInfo and GetLootSourceInfo(1)
    if not guid then return OPEN_WATER end
    local kind, _, _, _, _, objectID = strsplit("-", guid)
    objectID = tonumber(objectID)
    if kind ~= "GameObject" or not objectID or objectID == BOBBER_ID then return OPEN_WATER end
    return POOL_NAMES[objectID] or ("Fishing pool #" .. objectID)
end

local function RecordCatch()
    if lootRecorded then return end
    lootRecorded = true

    local location, source = GetLocation(), GetLootSourceName()
    FishingModeDB.stats[location] = FishingModeDB.stats[location] or {}
    local loc = FishingModeDB.stats[location]
    loc[source] = loc[source] or { catches = 0, items = {} }
    local src = loc[source]
    src.catches = src.catches + 1

    for i = 1, GetNumLootItems() do
        local link = GetLootSlotLink(i)
        if link then
            local _, _, quantity = GetLootSlotInfo(i)
            local itemID = GetItemInstant(link)
            local entry = src.items[itemID] or { count = 0, link = link }
            entry.count = entry.count + (quantity or 1)
            src.items[itemID] = entry
        end
    end
end

-- Stats window

local function SortedKeys(t, valueOf)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return valueOf(t[a]) > valueOf(t[b]) end)
    return keys
end


-- "12%" share of n in total
local function Pct(n, total)
    if total <= 0 then return "0%" end
    return ("%d%%"):format(math.floor(n / total * 100 + 0.5))
end

-- Item lines, most-looted first; % = share of all items in this group
local function ItemText(items)
    local lines = {}
    local totalItems = 0
    for _, e in pairs(items) do totalItems = totalItems + e.count end
    for _, itemID in ipairs(SortedKeys(items, function(e) return e.count end)) do
        local e = items[itemID]
        lines[#lines + 1] = ("%s%s  x%d  |cff999999(%s)|r"):format("      ", e.link, e.count, Pct(e.count, totalItems))
    end
    return table.concat(lines, "\n")
end

-- Adds one item table's counts into another
local function MergeItems(into, items)
    for itemID, e in pairs(items) do
        local t = into[itemID] or { count = 0, link = e.link }
        t.count = t.count + e.count
        into[itemID] = t
    end
end

-- Both builders return the top line and a list of foldable rows:
-- { key = for remembering if it's folded, level = 0 or 1, header = text, body = items under it }

-- "Pools & wrecks" category: each type of school/wreck, all zones combined
local function BuildPoolRows()
    local pools, total = {}, 0
    for _, loc in pairs(FishingModeDB.stats) do
        for source, src in pairs(loc) do
            if source ~= OPEN_WATER then
                local p = pools[source] or { catches = 0, items = {} }
                p.catches = p.catches + src.catches
                MergeItems(p.items, src.items)
                pools[source] = p
                total = total + src.catches
            end
        end
    end
    if total == 0 then return "No schools of fish or wrecks fished yet.\n\nKeep your mouse on the pool while you fish. The game doesn't tell addons which pool a catch came from, so FishingMode reads the pool's name from its tooltip.", {} end

    local rows = {}
    for _, name in ipairs(SortedKeys(pools, function(p) return p.catches end)) do
        local p = pools[name]
        rows[#rows + 1] = {
            key = "pool:" .. name,
            level = 0,
            header = ("|cffffd100%s|r  (%d catches, %s)"):format(name, p.catches, Pct(p.catches, total)),
            body = ItemText(p.items),
        }
    end
    return ("Pool & wreck catches: %d"):format(total), rows
end

-- "Open water" category: Zone > Subzone > items (pools and wrecks are left out)
local function BuildZoneRows()
    local zones, total = {}, 0
    for location, loc in pairs(FishingModeDB.stats) do
        local src = loc[OPEN_WATER]
        if src then
            local zone, sub = location:match("^(.-) %- (.+)$")
            zone, sub = zone or location, sub or location -- no subzone: use the zone name
            zones[zone] = zones[zone] or { catches = 0, subs = {} }
            zones[zone].subs[sub] = src
            zones[zone].catches = zones[zone].catches + src.catches
            total = total + src.catches
        end
    end
    if total == 0 then return "Nothing caught in open water yet. Go fishing!", {} end

    local rows = {}
    for _, zone in ipairs(SortedKeys(zones, function(z) return z.catches end)) do
        local z = zones[zone]
        rows[#rows + 1] = {
            key = zone,
            level = 0,
            header = ("|cffffd100%s|r  (%d catches, %s)"):format(zone, z.catches, Pct(z.catches, total)),
        }
        if not FishingModeDB.collapsedZones[zone] then -- a folded zone hides its subzones
            for _, sub in ipairs(SortedKeys(z.subs, function(s) return s.catches end)) do
                local src = z.subs[sub]
                rows[#rows + 1] = {
                    key = zone .. " - " .. sub,
                    level = 1,
                    header = ("|cff33ccff%s|r  (%d, %s)"):format(sub, src.catches, Pct(src.catches, z.catches)),
                    body = ItemText(src.items),
                }
            end
        end
    end
    return ("Open water catches: %d"):format(total), rows
end

-- Puts the scrolling stats list into a frame; it redraws every time it's shown
local function BuildStats(f, top)
    local scroll = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 12, top or -8)
    scroll:SetPoint("BOTTOMRIGHT", -30, 10)

    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(330, 1)
    scroll:SetScrollChild(content)

    local text = content:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    text:SetPoint("TOPLEFT")
    text:SetWidth(330)
    text:SetJustifyH("LEFT")

    -- One row per zone, subzone or pool: a clickable header with a +/- icon, items under it
    local Render
    local rows = {}
    local function GetRow(i)
        if rows[i] then return rows[i] end
        local row = CreateFrame("Button", nil, content)
        row:SetHeight(18)
        row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")

        row.icon = row:CreateTexture(nil, "ARTWORK")
        row.icon:SetSize(14, 14)
        row.icon:SetPoint("LEFT")

        row.header = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
        row.header:SetPoint("LEFT", row.icon, "RIGHT", 4, 0)
        row.header:SetPoint("RIGHT")
        row.header:SetJustifyH("LEFT")
        row.header:SetWordWrap(false)

        row.body = content:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
        row.body:SetPoint("TOPLEFT", row, "BOTTOMLEFT", 0, -2)
        row.body:SetJustifyH("LEFT")

        row:SetScript("OnClick", function(self)
            local collapsed = FishingModeDB.collapsedZones
            collapsed[self.key] = not collapsed[self.key] or nil
            Render(true)
        end)
        rows[i] = row
        return row
    end

    -- Buttons in the top-right corner: "Open water" and "Pools & wrecks"
    local view, buttons = "zones", {}
    function Render(keepScroll)
        local oldScroll = scroll:GetVerticalScroll()
        local top, list
        if view == "pools" then
            top, list = BuildPoolRows()
        else
            top, list = BuildZoneRows()
        end
        text:SetText(top)

        local y = text:GetStringHeight() + 6
        for i, entry in ipairs(list) do
            local row = GetRow(i)
            local collapsed = FishingModeDB.collapsedZones[entry.key]
            local indent = entry.level * 16
            if entry.level == 0 then y = y + 6 end -- space between zones/pools

            row.key = entry.key
            row.header:SetText(entry.header)
            row.icon:SetTexture(collapsed and "Interface\\Buttons\\UI-PlusButton-Up"
                or "Interface\\Buttons\\UI-MinusButton-Up")
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", indent, -y)
            row:SetWidth(330 - indent)
            row:Show()
            y = y + 20

            local showBody = entry.body and not collapsed
            row.body:SetWidth(330 - indent)
            row.body:SetText(entry.body or "")
            row.body:SetShown(showBody and true or false)
            if showBody then y = y + row.body:GetStringHeight() + 6 end
        end
        for i = #list + 1, #rows do
            rows[i]:Hide()
            rows[i].body:Hide()
        end

        content:SetHeight(y)
        -- stay in place when folding a row, go to the top otherwise
        local maxScroll = math.max(0, y - scroll:GetHeight())
        scroll:SetVerticalScroll(keepScroll and math.min(oldScroll, maxScroll) or 0)
        for name, b in pairs(buttons) do
            if name == view then b:Disable() else b:Enable() end
        end
    end
    local function AddViewButton(name, label, x)
        local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        b:SetSize(110, 22)
        b:SetPoint("TOPRIGHT", x, -8)
        b:SetText(label)
        b:SetScript("OnClick", function() view = name; Render() end)
        buttons[name] = b
    end
    AddViewButton("pools", "Pools & wrecks", -12)
    AddViewButton("zones", "Open water", -126)

    f:SetScript("OnShow", function() Render() end)
end

---------------------------------------------------------------------------
-- FishingMode window: Settings and Stats tabs
---------------------------------------------------------------------------
local menu

-- Styled like the game's Professions window: portrait frame with a round icon,
-- gold title, dark section panels with gold headers, icon tabs down the right.
local FISHING_ICON = "Interface\\Icons\\Trade_Fishing"

-- A dark section panel with a thin bronze border and a gold header
local function CreatePanel(parent, header)
    local p = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    p:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    p:SetBackdropColor(0.09, 0.07, 0.05, 0.85)
    p:SetBackdropBorderColor(0.6, 0.48, 0.3, 1)
    local h = p:CreateFontString(nil, "ARTWORK", "GameFontNormal") -- gold
    h:SetPoint("TOPLEFT", 16, -12)
    h:SetText(header)
    return p
end

-- The main window. Prefers the game's portrait frame; falls back to a basic one.
local function CreateWindow()
    local hasPortraitFrame = C_XMLUtil and C_XMLUtil.GetTemplateInfo
        and C_XMLUtil.GetTemplateInfo("PortraitFrameTemplate")
    local f = CreateFrame("Frame", "FishingModeFrame", UIParent,
        hasPortraitFrame and "PortraitFrameTemplate" or "BasicFrameTemplateWithInset")

    if f.SetTitle then f:SetTitle("FishingMode")
    elseif f.TitleText then f.TitleText:SetText("FishingMode") end

    if f.SetPortraitToAsset then
        f:SetPortraitToAsset(FISHING_ICON)
    else
        local portrait = f.portrait or (f.PortraitContainer and f.PortraitContainer.portrait)
        if portrait then SetPortraitToTexture(portrait, FISHING_ICON) end
    end
    return f
end

-- An icon tab on the right edge, like the Professions side tabs:
-- bronze frame with cut corners, bright yellow edge on the selected one
local TAB_TEXTURES = "Interface\\AddOns\\FishingMode\\Textures\\"

local function CreateSideTab(f, index, icon, tooltip, onClick)
    local tab = CreateFrame("CheckButton", nil, f)
    tab:SetSize(54, 54)
    tab:SetPoint("TOPLEFT", f, "TOPRIGHT", 1, -60 - (index - 1) * 57)

    local iconTexture = tab:CreateTexture(nil, "ARTWORK")
    iconTexture:SetTexture(icon)
    iconTexture:SetTexCoord(0.06, 0.94, 0.06, 0.94) -- trim the icon's own border
    iconTexture:SetPoint("TOPLEFT", 1, -4)
    iconTexture:SetPoint("BOTTOMRIGHT", -6, 4)

    -- Drawn over the icon, so it also cuts the icon's corners
    local frame = tab:CreateTexture(nil, "OVERLAY")
    frame:SetTexture(TAB_TEXTURES .. "TabFrame")
    frame:SetAllPoints()

    tab:SetCheckedTexture(TAB_TEXTURES .. "TabSelected")
    tab:GetCheckedTexture():SetDrawLayer("OVERLAY", 1)
    tab:SetHighlightTexture(TAB_TEXTURES .. "TabSelected", "ADD")
    tab:GetHighlightTexture():SetAlpha(0.4)

    tab:SetScript("OnClick", onClick)
    tab:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(tooltip)
        GameTooltip:Show()
    end)
    tab:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return tab
end

local function CreateMenu()
    local f = CreateWindow()
    f:SetSize(420, 630)
    f:SetPoint("CENTER")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetFrameStrata("HIGH")
    f:Hide()
    tinsert(UISpecialFrames, "FishingModeFrame") -- close with Escape

    -- One page per tab, filling the window below the title bar
    f.pages, f.tabs = {}, {}
    local function AddTab(name, label, icon, index)
        local page = CreateFrame("Frame", nil, f)
        page:SetPoint("TOPLEFT", 12, -64)
        page:SetPoint("BOTTOMRIGHT", -12, 12)
        page:Hide()
        f.pages[name] = page
        f.tabs[name] = CreateSideTab(f, index, icon, label, function() f:SelectTab(name) end)
        return page
    end

    function f:SelectTab(name)
        for n, page in pairs(self.pages) do
            page:SetShown(n == name)
            self.tabs[n]:SetChecked(n == name)
        end
    end

    -- Settings tab: a "Fishing" panel for the key, a "Sound" panel below it
    local settings = AddTab("settings", "Settings", "Interface\\Icons\\INV_Misc_Gear_01", 1)
    local keyPanel = CreatePanel(settings, "Fishing")
    keyPanel:SetPoint("TOPLEFT")
    keyPanel:SetPoint("TOPRIGHT")
    keyPanel:SetHeight(212)
    local soundPanel = CreatePanel(settings, "Sound while fishing")
    soundPanel:SetPoint("TOPLEFT", keyPanel, "BOTTOMLEFT", 0, -6)
    soundPanel:SetPoint("BOTTOMRIGHT")
    BuildSettings(keyPanel, -36, soundPanel, -32)
    settings:SetScript("OnShow", keyPanel:GetScript("OnShow")) -- refresh when the tab opens

    -- Stats tab: one panel with the scrolling list
    local stats = AddTab("stats", "Stats", FISHING_ICON, 2)
    local statsPanel = CreatePanel(stats, "Fishing Stats")
    statsPanel:SetAllPoints()
    BuildStats(statsPanel, -34)

    f:SelectTab("settings")
    return f
end

-- Opens the window on a tab; if it's already open on that tab, closes it
local function ToggleMenu(tab)
    menu = menu or CreateMenu()
    tab = tab or "settings"
    if menu:IsShown() and menu.pages[tab]:IsShown() then
        menu:Hide()
    else
        menu:SelectTab(tab)
        menu:Show()
    end
end

StaticPopupDialogs["FISHINGMODE_RESET_STATS"] = {
    text = "Reset all FishingMode stats?\nThis clears them for every character and can't be undone.",
    button1 = YES,
    button2 = NO,
    OnAccept = function()
        wipe(FishingModeDB.stats)
        wipe(FishingModeDB.collapsedZones)
        local page = menu and menu.pages.stats
        if page and page:IsVisible() then -- redraw the open stats tab
            page:Hide()
            page:Show()
        end
        Print("Stats reset.")
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local function IsFishingSpell(spellID)
    return spellID and GetSpellName(spellID) == FISHING
end

local function LoadSettings()
    FishingModeDB = FishingModeDB or {}
    local db = FishingModeDB
    db.key = db.key or "X"
    if db.soundEnabled == nil then db.soundEnabled = true end
    db.sound = db.sound or {}
    for _, s in ipairs(SOUNDS) do
        if db.sound[s.key] == nil then db.sound[s.key] = s.default end
    end
    db.stats = db.stats or {}
    db.collapsedZones = db.collapsedZones or {} -- rows folded up in the stats list (zones, subzones, pools)
    db.minimapAngle = db.minimapAngle or 225 -- bottom-left of the minimap
    if db.minimapShown == nil then db.minimapShown = true end
    if db.lootWarning == nil then db.lootWarning = true end
    if db.openClams == nil then db.openClams = true end
    if db.openChests == nil then db.openChests = true end
end

owner:RegisterEvent("ADDON_LOADED")
owner:RegisterEvent("PLAYER_LOGOUT")
owner:RegisterEvent("UNIT_SPELLCAST_CHANNEL_START")
owner:RegisterEvent("UNIT_SPELLCAST_CHANNEL_STOP")
owner:RegisterEvent("LOOT_READY")
owner:RegisterEvent("LOOT_CLOSED")
owner:RegisterEvent("BAG_UPDATE_DELAYED")
owner:RegisterEvent("PLAYER_REGEN_DISABLED")
owner:RegisterEvent("PLAYER_REGEN_ENABLED")
owner:RegisterEvent("PLAYER_DEAD")

owner:SetScript("OnEvent", function(self, event, arg1, arg2, arg3)
    if event == "ADDON_LOADED" then
        if arg1 == ADDON then LoadSettings() end
        return
    elseif event == "PLAYER_REGEN_DISABLED" then
        -- fires just before combat lockdown, so we can still unbind and swap gear
        if active then Exit("entered combat") end
        return
    elseif event == "PLAYER_DEAD" then
        -- dying without combat first, e.g. drowning or falling
        if active then Exit("you died") end
        return
    elseif event == "PLAYER_REGEN_ENABLED" then
        if not active then Unbind() end -- in case unbinding was blocked in combat
        return
    elseif event == "LOOT_READY" and IsFishingLoot() then
        RecordCatch() -- stats are kept in and out of fishing mode
        lootOpenedAt = lootOpenedAt or GetTime()
        if active then
            if not fishing then BindCast() end -- key asks first until the loot is gone
            for i = GetNumLootItems(), 1, -1 do LootSlot(i) end
        end
        return
    elseif event == "LOOT_READY" then
        -- a clam/chest the key just opened: loot it like a catch
        if active and openedItemAt and GetTime() - openedItemAt < 3 then
            openedItemAt = nil
            for i = GetNumLootItems(), 1, -1 do LootSlot(i) end
        end
        return
    elseif event == "BAG_UPDATE_DELAYED" then
        -- a clam/chest arrived or was opened: update what the key does
        if active and not fishing and not lootOpenedAt then BindCast() end
        return
    elseif event == "LOOT_CLOSED" then
        lootRecorded = false
        lootOpenedAt = nil
        HideLootPrompt()
        if active and not fishing then BindCast() end
        return
    end

    if not active then return end

    if event == "PLAYER_LOGOUT" then
        RestoreCVars() -- don't leave the game muted after logging out mid-fishing
    -- channel events: unit, castGUID, spellID
    elseif event == "UNIT_SPELLCAST_CHANNEL_START" and arg1 == "player" and IsFishingSpell(arg3) then
        fishing = true
        lootOpenedAt = nil -- casting leaves any old loot behind
        HideLootPrompt()
        BindInteract()   -- bobber is out: key now interacts with it
    elseif event == "UNIT_SPELLCAST_CHANNEL_STOP" and arg1 == "player" and IsFishingSpell(arg3) then
        fishing = false
        BindCast()       -- fishing ended: key casts again
    end
end)

---------------------------------------------------------------------------
-- Minimap button: left-click toggles fishing mode, right-click opens the
-- FishingMode window, drag to move it around the minimap
---------------------------------------------------------------------------
local function ToggleFishing()
    if active then Exit() else Enter() end
end
FishingMode_Toggle = ToggleFishing -- called by the key binding in Bindings.xml
BINDING_HEADER_FISHINGMODE = "FishingMode"
BINDING_NAME_FISHINGMODE_TOGGLE = "Turn fishing mode on/off"

local mm = CreateFrame("Button", "FishingModeMinimapButton", Minimap)
mm:SetSize(31, 31)
mm:SetFrameStrata("MEDIUM")
mm:SetFrameLevel(8)
mm:RegisterForClicks("LeftButtonUp", "RightButtonUp")
mm:RegisterForDrag("LeftButton")
mm:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

local mmBackground = mm:CreateTexture(nil, "BACKGROUND")
mmBackground:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
mmBackground:SetSize(20, 20)
mmBackground:SetPoint("TOPLEFT", 7, -5)

local mmIcon = mm:CreateTexture(nil, "ARTWORK")
mmIcon:SetTexture("Interface\\Icons\\Trade_Fishing")
mmIcon:SetSize(17, 17)
mmIcon:SetPoint("TOPLEFT", 7, -6)

local mmBorder = mm:CreateTexture(nil, "OVERLAY")
mmBorder:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
mmBorder:SetSize(53, 53)
mmBorder:SetPoint("TOPLEFT")

local function PlaceMinimapButton()
    local angle = math.rad(FishingModeDB.minimapAngle or 225)
    local width = Minimap:GetWidth()
    local radius = (width and width > 0) and (width / 2 + 5) or 80 -- size can be 0 early on
    mm:ClearAllPoints()
    mm:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
    mm:SetFrameLevel(Minimap:GetFrameLevel() + 8) -- stay above the minimap's own art
    mm:SetShown(FishingModeDB.minimapShown)
end

SetMinimapShown = function(shown)
    FishingModeDB.minimapShown = shown
    mm:SetShown(shown)
    if not shown then
        Print("Minimap button hidden. Turn it back on in /fishingmode options.")
    end
end

local function ShowMinimapTooltip(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("FishingMode")
    GameTooltip:AddLine(active and "|cff00ff00Fishing mode ON|r" or "|cff999999Fishing mode OFF|r")
    GameTooltip:AddLine("Left-click: turn fishing mode on/off", 1, 1, 1)
    GameTooltip:AddLine("Right-click: open the FishingMode window", 1, 1, 1)
    GameTooltip:AddLine("Drag: move this button", 1, 1, 1)
    GameTooltip:Show()
end

mm:SetScript("OnClick", function(self, button)
    if button == "RightButton" then
        ToggleMenu()
    else
        ToggleFishing()
    end
    if GameTooltip:IsOwned(self) then ShowMinimapTooltip(self) end
end)
mm:SetScript("OnEnter", ShowMinimapTooltip)
mm:SetScript("OnLeave", function() GameTooltip:Hide() end)

mm:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", function()
        local mx, my = Minimap:GetCenter()
        local cx, cy = GetCursorPosition()
        local scale = Minimap:GetEffectiveScale()
        FishingModeDB.minimapAngle = math.deg(math.atan2(cy / scale - my, cx / scale - mx))
        PlaceMinimapButton()
    end)
end)
mm:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)

-- Settings are loaded by then, so the saved position is known
local mmLoader = CreateFrame("Frame")
mmLoader:RegisterEvent("PLAYER_LOGIN")
mmLoader:RegisterEvent("PLAYER_ENTERING_WORLD") -- again after zoning, in case the minimap was rebuilt
mmLoader:SetScript("OnEvent", PlaceMinimapButton)

---------------------------------------------------------------------------
-- Slash command
---------------------------------------------------------------------------
SLASH_FISHINGMODE1 = "/fishingmode"
SlashCmdList["FISHINGMODE"] = function(msg)
    local cmd, rest = msg:match("^(%S*)%s*(.-)$")
    cmd = cmd:lower()

    if cmd == "options" or cmd == "config" or cmd == "menu" then
        ToggleMenu("settings")
    elseif cmd == "stats" then
        if rest:lower() == "reset" then
            StaticPopup_Show("FISHINGMODE_RESET_STATS")
        else
            ToggleMenu("stats")
        end
    elseif cmd == "key" then
        if rest == "" then
            Print("Current key: " .. FishingModeDB.key .. "  (change with /fishingmode key G)")
        else
            SetKey(rest:upper())
        end
    else
        ToggleFishing()
    end
end
