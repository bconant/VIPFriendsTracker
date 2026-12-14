local addonName = ...
local PREFIX = "|cff33ff99VIP Friends Tracker:|r "
local QUESTION_MARK = "Interface\\Icons\\INV_Misc_QuestionMark"
local CLASS_CIRCLES = "Interface\\TargetingFrame\\UI-Classes-Circles"
local CLASSIC_RACES = "Interface\\Glues\\CharacterCreate\\UI-CharacterCreate-Races"

local frame = CreateFrame("Frame")
local initialized = false
local refreshPending = false
local lastEligible = {}
local portraitButtons = {}
local iconSize = 36
local iconSpacing = 6
local tracker
local refresh
local optionsPanel

---------------------------------------------------------------------------
-- Name helpers
---------------------------------------------------------------------------

-- Lower-case and strip spaces, hyphens and apostrophes. Wrapped so only one
-- value is returned (gsub also returns a match count).
local function normalize(name)
    if type(name) ~= "string" or name == "" then
        return nil
    end
    local key = name:lower():gsub("[%s%-']", "")
    if key == "" then
        return nil
    end
    return key
end

-- "Name-Realm" -> "Name"
local function stripRealm(name)
    if type(name) ~= "string" then
        return nil
    end
    return name:match("^([^%-]+)%-") or name
end

-- "Name#1234" -> "Name"
local function shortBattleTag(tag)
    if type(tag) ~= "string" then
        return nil
    end
    return tag:match("^([^#]+)#") or tag
end

---------------------------------------------------------------------------
-- Saved variables (must run on ADDON_LOADED, not at file load)
---------------------------------------------------------------------------

local function initDatabase()
    GroupPingDB = GroupPingDB or {}
    GroupPingDB.characters = GroupPingDB.characters or {}
    GroupPingDB.layout = GroupPingDB.layout or "horizontal"
    GroupPingDB.scale = GroupPingDB.scale or 1
    for setting, default in pairs({
        showGlow = true,
        showArrows = true,
        alerts = true,
        locked = false,
        arrowSize = 16,
        ringSize = 2,
        glowIntensity = 0.9,
    }) do
        if GroupPingDB[setting] == nil then
            GroupPingDB[setting] = default
        end
    end
    if type(GroupPingDB.ringColor) ~= "table" then
        GroupPingDB.ringColor = { 0.25, 0.6, 1 }
    end

    local migrated = {}
    for key, character in pairs(GroupPingDB.characters) do
        if type(character) == "string" then
            character = { name = character }
        end

        if type(character) == "table" then
            character.name = character.name or key
            local normalizedKey = normalize(character.name) or normalize(key)
            if normalizedKey then
                local existing = migrated[normalizedKey]
                if not existing then
                    migrated[normalizedKey] = character
                else
                    for field, value in pairs(character) do
                        if existing[field] == nil then
                            existing[field] = value
                        end
                    end
                end
            end
        end
    end
    GroupPingDB.characters = migrated
end

local function getWatchedNames()
    return GroupPingDB.characters
end

---------------------------------------------------------------------------
-- Friend lookups (character friends + Battle.net friends)
---------------------------------------------------------------------------

local function entryScore(entry)
    return (entry.inviteable and 2 or 0) + (entry.connected and 1 or 0)
end

-- Register a friend entry under a lookup key, preferring entries that are
-- online / invitable when several friends share an alias.
local function addAlias(statuses, alias, entry)
    local key = normalize(alias)
    if not key then
        return
    end
    local existing = statuses[key]
    if not existing or entryScore(entry) > entryScore(existing) then
        statuses[key] = entry
    end
end

local function collectCharacterFriends(statuses)
    if not (C_FriendList and C_FriendList.GetNumFriends and C_FriendList.GetFriendInfoByIndex) then
        return
    end

    local myRealm = GetNormalizedRealmName and GetNormalizedRealmName()
    for index = 1, C_FriendList.GetNumFriends() or 0 do
        local info = C_FriendList.GetFriendInfoByIndex(index)
        if info and info.name then
            local online = info.connected and true or false
            local entry = {
                source = "character",
                name = info.name,
                characterName = info.name,
                connected = online,
                inviteable = online,
                guid = info.guid,
                className = info.className,
            }

            addAlias(statuses, info.name, entry)
            local short = stripRealm(info.name)
            addAlias(statuses, short, entry)
            if myRealm and short == info.name then
                -- Same-realm friends are listed without a realm; also match "Name-MyRealm".
                addAlias(statuses, info.name .. "-" .. myRealm, entry)
            end
        end
    end
end

local function getBNetGameAccounts(friendIndex, accountInfo)
    local accounts = {}
    if C_BattleNet.GetFriendNumGameAccounts and C_BattleNet.GetFriendGameAccountInfo then
        for gameIndex = 1, C_BattleNet.GetFriendNumGameAccounts(friendIndex) or 0 do
            local game = C_BattleNet.GetFriendGameAccountInfo(friendIndex, gameIndex)
            if game then
                accounts[#accounts + 1] = game
            end
        end
    end
    if #accounts == 0 and accountInfo.gameAccountInfo then
        accounts[1] = accountInfo.gameAccountInfo
    end
    return accounts
end

-- True when the Battle.net game account is logged into the same WoW game as us.
local function isPlayingThisGame(game)
    if not game.isOnline or not game.characterName or game.characterName == "" then
        return false
    end
    if game.clientProgram ~= (BNET_CLIENT_WOW or "WoW") then
        return false
    end
    if game.wowProjectID and WOW_PROJECT_ID and game.wowProjectID ~= WOW_PROJECT_ID then
        return false
    end
    if game.isInCurrentRegion == false then
        return false
    end
    return true
end

local function collectBattleNetFriends(statuses)
    if not (C_BattleNet and C_BattleNet.GetFriendAccountInfo and BNGetNumFriends) then
        return
    end

    for index = 1, BNGetNumFriends() or 0 do
        local account = C_BattleNet.GetFriendAccountInfo(index)
        if account then
            local playing
            for _, game in ipairs(getBNetGameAccounts(index, account)) do
                if isPlayingThisGame(game) then
                    playing = game
                    break
                end
            end

            local bnetOnline = (account.gameAccountInfo and account.gameAccountInfo.isOnline) and true or false
            local characterName
            if playing then
                characterName = playing.characterName
                if playing.realmName and playing.realmName ~= "" then
                    characterName = characterName .. "-" .. playing.realmName
                end
            end

            local entry = {
                source = "bnet",
                name = account.battleTag or "Battle.net friend",
                battleTag = account.battleTag,
                bnetOnline = bnetOnline,
                connected = playing ~= nil,
                inviteable = playing ~= nil,
                characterName = characterName,
                gameAccountID = playing and playing.gameAccountID,
                guid = playing and playing.playerGuid,
                className = playing and playing.className,
                raceName = playing and playing.raceName,
            }

            addAlias(statuses, account.battleTag, entry)
            addAlias(statuses, shortBattleTag(account.battleTag), entry)
            if playing then
                addAlias(statuses, playing.characterName, entry)
                addAlias(statuses, characterName, entry)
            end
        end
    end
end

local function getFriendStatuses()
    local statuses = {}
    collectCharacterFriends(statuses)
    collectBattleNetFriends(statuses)
    return statuses
end

---------------------------------------------------------------------------
-- Appearance (race / sex / class) so portraits don't show a question mark
---------------------------------------------------------------------------

local classFileByLocalized
local function classFileFromLocalized(name)
    if type(name) ~= "string" then
        return nil
    end
    if not classFileByLocalized then
        classFileByLocalized = {}
        for _, names in ipairs({ LOCALIZED_CLASS_NAMES_MALE or {}, LOCALIZED_CLASS_NAMES_FEMALE or {} }) do
            for classFile, localized in pairs(names) do
                classFileByLocalized[localized] = classFile
            end
        end
    end
    if classFileByLocalized[name] then
        return classFileByLocalized[name]
    end
    local upper = name:upper():gsub("%s", "")
    if CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[upper] then
        return upper
    end
    return nil
end

local raceFileByName
local function raceFileFromName(name)
    local key = normalize(name)
    if not key then
        return nil
    end
    if not raceFileByName then
        raceFileByName = {}
        if C_CreatureInfo and C_CreatureInfo.GetRaceInfo then
            for raceID = 1, 100 do
                local info = C_CreatureInfo.GetRaceInfo(raceID)
                if info and info.clientFileString then
                    local fileKey = normalize(info.clientFileString)
                    local nameKey = normalize(info.raceName)
                    if fileKey then
                        raceFileByName[fileKey] = info.clientFileString
                    end
                    if nameKey then
                        raceFileByName[nameKey] = info.clientFileString
                    end
                end
            end
        end
    end
    return raceFileByName[key] or name
end

-- Copy whatever appearance info we can find onto the saved character so the
-- icon survives while the friend is offline.
local function learnAppearance(character, friend)
    if not friend then
        return
    end

    local className = friend.className
    local classFile = classFileFromLocalized(friend.className)
    local raceName = friend.raceName
    local raceFile = friend.raceName and raceFileFromName(friend.raceName)
    local sex

    if friend.guid and GetPlayerInfoByGUID then
        local ok, locClass, engClass, locRace, engRace, guidSex = pcall(GetPlayerInfoByGUID, friend.guid)
        if ok then
            className = locClass or className
            classFile = engClass or classFile
            raceName = locRace or raceName
            raceFile = engRace or raceFile
            sex = guidSex
        end
    end

    character.className = className or character.className
    character.classFile = classFile or character.classFile
    character.raceName = raceName or character.raceName
    character.raceFile = raceFile or character.raceFile
    if sex == 2 or sex == 3 then
        character.sex = sex
    end
    if friend.characterName then
        character.lastCharacter = friend.characterName
    end
end

local RACE_ATLAS_TOKENS = {
    Scourge = "undead",
    HighmountainTauren = "highmountain",
    LightforgedDraenei = "lightforged",
    ZandalariTroll = "zandalari",
    KulTiran = "kultiran",
    DarkIronDwarf = "darkirondwarf",
    MagharOrc = "magharorc",
    EarthenDwarf = "earthen",
}

local function setRaceIcon(texture, raceFile, sex)
    if type(raceFile) ~= "string" or (sex ~= 2 and sex ~= 3) then
        return false
    end
    local gender = sex == 3 and "female" or "male"

    if texture.SetAtlas and C_Texture and C_Texture.GetAtlasInfo then
        local tokens = {}
        if RACE_ATLAS_TOKENS[raceFile] then
            tokens[#tokens + 1] = RACE_ATLAS_TOKENS[raceFile]
        end
        tokens[#tokens + 1] = raceFile:lower()

        for _, token in ipairs(tokens) do
            for _, pattern in ipairs({ "raceicon128-%s-%s", "raceicon-%s-%s" }) do
                local atlas = pattern:format(token, gender)
                if C_Texture.GetAtlasInfo(atlas) then
                    texture:SetAtlas(atlas)
                    return true
                end
            end
        end
    end

    local coords = RACE_ICON_TCOORDS and RACE_ICON_TCOORDS[raceFile:upper() .. "_" .. gender:upper()]
    if coords then
        texture:SetTexture(CLASSIC_RACES)
        texture:SetTexCoord(unpack(coords))
        return true
    end

    return false
end

local function setClassIcon(texture, classFile)
    local coords = classFile and CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[classFile]
    if not coords then
        return false
    end
    texture:SetTexture(CLASS_CIRCLES)
    texture:SetTexCoord(unpack(coords))
    return true
end

---------------------------------------------------------------------------
-- Group helpers
---------------------------------------------------------------------------

-- Returns the unit token for this character if they're in our group.
local function findGroupUnit(characterName)
    local target = normalize(characterName)
    if not target then
        return nil
    end
    local targetShort = normalize(stripRealm(characterName))

    local units = {}
    if IsInRaid() then
        for index = 1, 40 do
            units[#units + 1] = "raid" .. index
        end
    else
        for index = 1, 4 do
            units[#units + 1] = "party" .. index
        end
    end

    for _, unit in ipairs(units) do
        if UnitExists(unit) then
            local name, realm = UnitFullName(unit)
            if name then
                local fullName = (realm and realm ~= "") and (name .. "-" .. realm) or name
                local nameKey = normalize(name)
                if normalize(fullName) == target or nameKey == target or nameKey == targetShort then
                    return unit
                end
            end
        end
    end

    return nil
end

local function inviteFriend(character, friend)
    if not friend or not friend.inviteable then
        print(PREFIX .. character.name .. " is not online in this game.")
        return
    end
    if friend.characterName and findGroupUnit(friend.characterName) then
        print(PREFIX .. character.name .. " is already in your group.")
        return
    end

    if friend.gameAccountID and BNInviteFriend then
        BNInviteFriend(friend.gameAccountID)
    elseif C_PartyInfo and C_PartyInfo.InviteUnit then
        C_PartyInfo.InviteUnit(friend.characterName)
    elseif InviteUnit then
        InviteUnit(friend.characterName)
    else
        print(PREFIX .. "No invite API is available in this client.")
        return
    end
    print(PREFIX .. "Invited " .. (friend.characterName or character.name) .. ".")
end

---------------------------------------------------------------------------
-- Tracker frame
---------------------------------------------------------------------------

local saveTrackerPosition

local function startMovingOnShift()
    if IsShiftKeyDown() and not GroupPingDB.locked then
        tracker:StartMoving()
    end
end

tracker = CreateFrame("Frame", "VIPFriendsTrackerFrame", UIParent)
tracker:SetClampedToScreen(true)
tracker:SetMovable(true)
tracker:EnableMouse(true)
tracker:RegisterForDrag("LeftButton")
tracker:SetScript("OnDragStart", startMovingOnShift)
tracker:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    saveTrackerPosition()
end)

-- The saved position is in UIParent units, so it stays put when the scale changes.
local function placeTracker()
    tracker:SetScale(GroupPingDB.scale or 1)
    local scale = tracker:GetScale()
    tracker:ClearAllPoints()
    local position = GroupPingDB.position
    if position and position.x and position.y then
        tracker:SetPoint("CENTER", UIParent, "CENTER", position.x / scale, position.y / scale)
    else
        tracker:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    end
end

saveTrackerPosition = function()
    local x, y = tracker:GetCenter()
    if not x or not y then
        return
    end

    local scale = tracker:GetScale()
    GroupPingDB.position = {
        x = x * scale - UIParent:GetWidth() / 2,
        y = y * scale - UIParent:GetHeight() / 2,
    }
    placeTracker()
end

---------------------------------------------------------------------------
-- Direction arrows (points toward a group member, like a waypoint arrow)
---------------------------------------------------------------------------

local ARROW_TEXTURE = "Interface\\Minimap\\MinimapArrow"

-- Returns the angle to turn an up-pointing arrow (radians, counter-clockwise)
-- and the distance in yards, or nil when positions aren't available (e.g.
-- inside instances, or the unit is on another continent).
-- World axes: UnitPosition returns (north, west); GetPlayerFacing is 0 at
-- north and increases counter-clockwise.
local function getDirectionToUnit(unit)
    if not (UnitPosition and GetPlayerFacing) then
        return nil
    end
    local facing = GetPlayerFacing()
    if not facing then
        return nil
    end
    local playerNorth, playerWest, _, playerInstance = UnitPosition("player")
    local unitNorth, unitWest, _, unitInstance = UnitPosition(unit)
    if not playerNorth or not unitNorth or playerInstance ~= unitInstance then
        return nil
    end

    local dNorth, dWest = unitNorth - playerNorth, unitWest - playerWest
    local distance = math.sqrt(dNorth * dNorth + dWest * dWest)
    return math.atan2(dWest, dNorth) - facing, distance
end

local function updateArrow(button)
    local arrow = button.arrow
    local unit = button.groupUnit
    if not (arrow and GroupPingDB.showArrows and unit and button:IsShown() and UnitExists(unit)) then
        if arrow then
            arrow:Hide()
        end
        return
    end

    local angle, distance = getDirectionToUnit(unit)
    if not angle then
        arrow:Hide()
        return
    end
    if arrow.SetRotation then
        arrow:SetRotation(angle)
    end
    -- Fade when you're practically standing on them.
    arrow:SetAlpha(distance < 5 and 0.35 or 1)
    arrow:Show()
end

local arrowElapsed = 0
tracker:SetScript("OnUpdate", function(_, elapsed)
    arrowElapsed = arrowElapsed + elapsed
    if arrowElapsed < 0.05 then
        return
    end
    arrowElapsed = 0
    for _, button in ipairs(portraitButtons) do
        if button.groupUnit then
            updateArrow(button)
        end
    end
end)

local function setPortrait(button, character, unit)
    local texture = button.texture
    texture:SetTexCoord(0, 1, 0, 1)

    if unit and SetPortraitTexture and UnitIsVisible and UnitIsVisible(unit) then
        SetPortraitTexture(texture, unit)
    elseif not setRaceIcon(texture, character.raceFile, character.sex)
        and not setClassIcon(texture, character.classFile) then
        texture:SetTexture(QUESTION_MARK)
    end

    if character.online then
        texture:SetDesaturated(false)
        texture:SetAlpha(1)
    else
        texture:SetDesaturated(true)
        texture:SetAlpha(0.55)
    end
end

local function showTooltip(self)
    local character = self.character
    local friend = self.friend
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText(character.name)

    if character.online then
        GameTooltip:AddLine("Online", 0.2, 1, 0.2)
    elseif friend and friend.bnetOnline then
        GameTooltip:AddLine("Online on Battle.net (not in this game)", 1, 0.82, 0)
    else
        GameTooltip:AddLine("Offline", 0.6, 0.6, 0.6)
    end

    local who = (friend and friend.characterName) or character.lastCharacter
    if who and normalize(who) ~= normalize(character.name) then
        GameTooltip:AddLine(who, 1, 1, 1)
    end

    local details = character.raceName or ""
    if character.className then
        details = details ~= "" and (details .. " " .. character.className) or character.className
    end
    if details ~= "" then
        GameTooltip:AddLine(details, 1, 1, 1)
    end

    if self.inGroup then
        GameTooltip:AddLine("In your group", 0.5, 0.8, 1)
        local _, distance = getDirectionToUnit(self.groupUnit)
        if distance then
            GameTooltip:AddLine(string.format("%d yards away", distance), 1, 1, 1)
        end
    elseif character.online then
        GameTooltip:AddLine("Click to invite", 0.5, 0.8, 1)
    end
    if not GroupPingDB.locked then
        GameTooltip:AddLine("Shift-drag to move", 0.5, 0.5, 0.5)
    end
    GameTooltip:Show()
end

-- Soft pulsing ring shown behind the portrait when the friend is online and
-- in our group. Drawn below the dark backing, so only the part outside the
-- portrait circle is visible. Color, thickness and glow come from settings.
local GLOW_TEXTURE = "Interface\\GLUES\\Models\\UI_Draenei\\GenericGlow64"
local HALO_SPREAD = 5 -- how far the soft halo reaches beyond the crisp ring

local function createHalo(glow)
    local halo = glow:CreateTexture(nil, "BACKGROUND")
    halo:SetAllPoints()
    halo:SetTexture(GLOW_TEXTURE)
    halo:SetBlendMode("ADD")
    return halo
end

local function applyGlowStyle(glow)
    local color = GroupPingDB.ringColor
    local thickness = GroupPingDB.ringSize or 2
    local intensity = GroupPingDB.glowIntensity or 0.9

    local haloSize = iconSize + 2 * (thickness + HALO_SPREAD)
    glow:SetSize(haloSize, haloSize)
    glow.ring:SetSize(iconSize + 2 * thickness, iconSize + 2 * thickness)
    glow.ring:SetVertexColor(color[1], color[2], color[3], 0.85)

    -- Up to 100% fades the halo in; above that a second additive layer
    -- brightens it further.
    glow.halo:SetVertexColor(color[1], color[2], color[3], math.min(intensity, 1))
    glow.halo:SetShown(intensity > 0)
    glow.haloBoost:SetVertexColor(color[1], color[2], color[3], math.max(0, math.min(intensity - 1, 1)))
    glow.haloBoost:SetShown(intensity > 1)
end

local function createGroupGlow(button)
    local glow = CreateFrame("Frame", nil, button)
    glow:SetPoint("CENTER")
    glow:SetFrameLevel(math.max(0, button:GetFrameLevel() - 1))
    glow:Hide()

    glow.halo = createHalo(glow)
    glow.haloBoost = createHalo(glow)

    -- Crisp ring: a white disc slightly larger than the portrait, tinted by
    -- applyGlowStyle.
    local ring = glow:CreateTexture(nil, "ARTWORK")
    ring:SetPoint("CENTER")
    if ring.SetColorTexture then
        ring:SetColorTexture(1, 1, 1, 1)
    else
        ring:SetTexture(1, 1, 1, 1)
    end
    glow.ring = ring
    if glow.CreateMaskTexture and ring.AddMaskTexture then
        local mask = glow:CreateMaskTexture()
        mask:SetAllPoints(ring)
        mask:SetTexture("Interface\\CHARACTERFRAME\\TempPortraitAlphaMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        ring:AddMaskTexture(mask)
    end

    -- Gentle breathing pulse.
    if glow.CreateAnimationGroup then
        local pulse = glow:CreateAnimationGroup()
        pulse:SetLooping("BOUNCE")
        local fade = pulse:CreateAnimation("Alpha")
        fade:SetFromAlpha(1)
        fade:SetToAlpha(0.45)
        fade:SetDuration(1.2)
        if fade.SetSmoothing then
            fade:SetSmoothing("IN_OUT")
        end
        glow.pulse = pulse
    end

    applyGlowStyle(glow)
    button.groupGlow = glow
end

-- Re-apply ring and arrow settings to every portrait (cheap; no friend lookups).
local function applyAppearance()
    local arrowSize = GroupPingDB.arrowSize or 16
    local gap = (GroupPingDB.ringSize or 2) + 2
    for _, button in ipairs(portraitButtons) do
        applyGlowStyle(button.groupGlow)
        button.arrow:SetSize(arrowSize, arrowSize)
        button.arrow:ClearAllPoints()
        if GroupPingDB.layout == "vertical" then
            -- No room underneath in a column, so the arrow sits to the right.
            button.arrow:SetPoint("LEFT", button, "RIGHT", gap, 0)
        else
            button.arrow:SetPoint("TOP", button, "BOTTOM", 0, -gap)
        end
    end
end

local function setGroupGlow(button, shown)
    local glow = button.groupGlow
    if not glow then
        return
    end
    if shown then
        if not glow:IsShown() then
            glow:Show()
            if glow.pulse then
                glow.pulse:Play()
            end
        end
    elseif glow:IsShown() then
        if glow.pulse then
            glow.pulse:Stop()
        end
        glow:Hide()
    end
end

local function createButton(index)
    local button = CreateFrame("Button", nil, tracker)
    button:SetSize(iconSize, iconSize)
    button:RegisterForClicks("LeftButtonUp")
    button:RegisterForDrag("LeftButton")
    button:SetScript("OnDragStart", startMovingOnShift)
    button:SetScript("OnDragStop", function()
        tracker:StopMovingOrSizing()
        saveTrackerPosition()
    end)
    button:SetScript("OnClick", function(self)
        if IsShiftKeyDown() then
            return -- shift is reserved for moving the tracker
        end
        inviteFriend(self.character, self.friend)
    end)
    button:SetScript("OnEnter", showTooltip)
    button:SetScript("OnLeave", GameTooltip_Hide)

    -- Dark backing so the button is always visible, even if an icon fails to load.
    button.background = button:CreateTexture(nil, "BACKGROUND")
    button.background:SetAllPoints()
    if button.background.SetColorTexture then
        button.background:SetColorTexture(0, 0, 0, 0.6)
    else
        button.background:SetTexture(0, 0, 0, 0.6)
    end

    button.texture = button:CreateTexture(nil, "ARTWORK")
    button.texture:SetAllPoints()

    -- Use a separate MaskTexture for the round shape. The old Texture:SetMask()
    -- applies the icon's tex coords to the mask too, so cropped icons (class
    -- circles, race atlases) sampled a transparent corner and became invisible.
    if button.CreateMaskTexture and button.texture.AddMaskTexture then
        local mask = button:CreateMaskTexture()
        mask:SetAllPoints()
        mask:SetTexture("Interface\\CHARACTERFRAME\\TempPortraitAlphaMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        button.texture:AddMaskTexture(mask)
        button.background:AddMaskTexture(mask)
    end

    createGroupGlow(button)

    button.arrow = button:CreateTexture(nil, "OVERLAY")
    button.arrow:SetSize(GroupPingDB.arrowSize or 16, GroupPingDB.arrowSize or 16)
    button.arrow:SetTexture(ARROW_TEXTURE)
    button.arrow:Hide()

    portraitButtons[index] = button
    return button
end

local function updatePortraits(statuses)
    local characters = {}

    for key, character in pairs(getWatchedNames()) do
        local friend = statuses[key]
        character.online = friend ~= nil and friend.connected == true
        learnAppearance(character, friend)
        characters[#characters + 1] = { key = key, character = character, friend = friend }
    end

    table.sort(characters, function(left, right)
        return left.character.name:lower() < right.character.name:lower()
    end)

    for index, entry in ipairs(characters) do
        local button = portraitButtons[index] or createButton(index)
        local unit = entry.friend and entry.friend.connected and entry.friend.characterName
            and findGroupUnit(entry.friend.characterName)

        button.character = entry.character
        button.friend = entry.friend
        button.inGroup = unit ~= nil
        button.groupUnit = unit or nil
        button:ClearAllPoints()
        if GroupPingDB.layout == "vertical" then
            button:SetPoint("TOPLEFT", tracker, "TOPLEFT", 0, -((index - 1) * (iconSize + iconSpacing)))
        else
            button:SetPoint("TOPLEFT", tracker, "TOPLEFT", (index - 1) * (iconSize + iconSpacing), 0)
        end
        setPortrait(button, entry.character, unit)
        setGroupGlow(button, GroupPingDB.showGlow and entry.character.online and unit ~= nil)
        button:Show()
        updateArrow(button)
    end

    applyAppearance()

    for index = #characters + 1, #portraitButtons do
        local button = portraitButtons[index]
        button.groupUnit = nil
        button.arrow:Hide()
        button:Hide()
    end

    local count = #characters
    local length = math.max(iconSize, count * iconSize + math.max(0, count - 1) * iconSpacing)
    if GroupPingDB.layout == "vertical" then
        tracker:SetSize(iconSize, length)
    else
        tracker:SetSize(length, iconSize)
    end
end

---------------------------------------------------------------------------
-- Refresh
---------------------------------------------------------------------------

refresh = function(baseline)
    local statuses = getFriendStatuses()
    updatePortraits(statuses)

    for key, character in pairs(getWatchedNames()) do
        local friend = statuses[key]
        local eligible = friend ~= nil and friend.inviteable == true
            and not findGroupUnit(friend.characterName)

        if not baseline and GroupPingDB.alerts and eligible and not lastEligible[key] then
            print(PREFIX .. character.name .. " is online and not in your group. Click their portrait to invite.")
        end

        lastEligible[key] = eligible
    end

    initialized = true

    if optionsPanel and optionsPanel:IsVisible() then
        optionsPanel.refreshList(statuses)
    end
end

-- Friend events (especially Battle.net) fire in bursts; coalesce them.
local function scheduleRefresh()
    if refreshPending then
        return
    end
    if not (C_Timer and C_Timer.After) then
        refresh(false)
        return
    end
    refreshPending = true
    C_Timer.After(0.5, function()
        refreshPending = false
        refresh(false)
    end)
end

---------------------------------------------------------------------------
-- Status reports
---------------------------------------------------------------------------

local function listCharacters()
    local statuses = getFriendStatuses()
    local found = false

    for key, character in pairs(getWatchedNames()) do
        found = true
        local friend = statuses[key]
        if friend and friend.connected then
            local groupStatus = findGroupUnit(friend.characterName) and "in your group" or "not in your group"
            local who = friend.characterName and (" as " .. friend.characterName) or ""
            print(PREFIX .. character.name .. " - online" .. who .. ", " .. groupStatus .. ".")
        elseif friend and friend.bnetOnline then
            print(PREFIX .. character.name .. " - online on Battle.net, but not in this game.")
        elseif friend then
            print(PREFIX .. character.name .. " - offline.")
        else
            print(PREFIX .. character.name .. " - not found on your friends or Battle.net list.")
        end
    end

    if not found then
        print(PREFIX .. "No friends are being watched yet. Use /vip add <character name or BattleTag>.")
    end
end

local function debugCharacter(name)
    local key = normalize(name)
    print(PREFIX .. "Lookup key: " .. tostring(key))

    local character = key and GroupPingDB.characters[key]
    if not character then
        print(PREFIX .. "Not on your watch list (use /vip add first).")
    end

    local statuses = getFriendStatuses()
    local friend = key and statuses[key]
    if friend then
        print(PREFIX .. "Matched " .. friend.source .. " friend " .. tostring(friend.name)
            .. "; online=" .. tostring(friend.connected)
            .. "; character=" .. tostring(friend.characterName)
            .. "; GUID=" .. (friend.guid and "available" or "missing") .. ".")
    else
        print(PREFIX .. "No friend matched. Friend list entries:")
        if C_FriendList and C_FriendList.GetNumFriends then
            for index = 1, C_FriendList.GetNumFriends() or 0 do
                local info = C_FriendList.GetFriendInfoByIndex(index)
                if info and info.name then
                    print("  [char] " .. info.name .. " (key " .. tostring(normalize(info.name)) .. ")")
                end
            end
        end
        if C_BattleNet and C_BattleNet.GetFriendAccountInfo and BNGetNumFriends then
            for index = 1, BNGetNumFriends() or 0 do
                local account = C_BattleNet.GetFriendAccountInfo(index)
                if account and account.battleTag then
                    print("  [bnet] " .. account.battleTag .. " (key " .. tostring(normalize(account.battleTag))
                        .. " or " .. tostring(normalize(shortBattleTag(account.battleTag))) .. ")")
                end
            end
        end
    end

    if character then
        print(PREFIX .. "Saved appearance: race=" .. tostring(character.raceFile)
            .. "; sex=" .. tostring(character.sex)
            .. "; class=" .. tostring(character.classFile) .. ".")
    end
end

---------------------------------------------------------------------------
-- Watch list changes (shared by slash commands and the options panel)
---------------------------------------------------------------------------

local function trim(text)
    return (text or ""):gsub("^%s*(.-)%s*$", "%1")
end

local function addWatched(name)
    name = trim(name)
    local key = normalize(name)
    if not key then
        return false
    end
    if GroupPingDB.characters[key] then
        print(PREFIX .. name .. " is already being watched.")
        return false
    end

    GroupPingDB.characters[key] = { name = name }
    lastEligible[key] = false
    print(PREFIX .. "Now watching " .. name .. ".")
    refresh(false)
    return true
end

local function removeWatched(name)
    name = trim(name)
    local key = normalize(name)
    if key and GroupPingDB.characters[key] then
        local displayName = GroupPingDB.characters[key].name or name
        GroupPingDB.characters[key] = nil
        lastEligible[key] = nil
        print(PREFIX .. "Stopped watching " .. displayName .. ".")
        refresh(true)
        return true
    end
    print(PREFIX .. name .. " is not on your watch list.")
    return false
end

local function resetPosition()
    GroupPingDB.position = nil
    placeTracker()
    tracker:Show()
    refresh(true)
    print(PREFIX .. "Tracker moved back to the center of the screen.")
end

---------------------------------------------------------------------------
-- Options panel (Game Menu > Options > AddOns > VIP Friends Tracker)
---------------------------------------------------------------------------

local OPTIONS_NAME = "VIP Friends Tracker"
local MIN_SCALE, MAX_SCALE, SCALE_STEP = 0.5, 2, 0.1
local optionsCategory

local function createCheckbox(parent, label, getValue, setValue)
    local checkbox = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    checkbox:SetSize(26, 26)
    local text = checkbox.Text or checkbox.text
    if not text then
        text = checkbox:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
        text:SetPoint("LEFT", checkbox, "RIGHT", 2, 1)
    end
    text:SetFontObject("GameFontHighlight")
    text:SetText(label)
    checkbox:SetScript("OnClick", function(self)
        setValue(self:GetChecked() and true or false)
    end)
    checkbox.refreshValue = function()
        checkbox:SetChecked(getValue() and true or false)
    end
    return checkbox
end

local function createPanelButton(parent, label, width, onClick)
    local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    button:SetSize(width, 22)
    button:SetText(label)
    button:SetScript("OnClick", onClick)
    return button
end

local function createOptionsPanel()
    local panel = CreateFrame("Frame", "VIPFriendsTrackerOptionsPanel")
    panel.name = OPTIONS_NAME
    panel:Hide()

    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText(OPTIONS_NAME)

    local subtitle = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    subtitle:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
    subtitle:SetText("Watch your favorite friends, invite them with a click, and find them in your group.")

    -- Two columns: General (left) and Appearance (right) ---------------------
    local COLUMN_OFFSET = 300 -- x distance from the left column to the right column
    local LABEL_WIDTH = 135   -- room for "Label: value" before the -/+ buttons

    local generalHeader = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    generalHeader:SetPoint("TOPLEFT", subtitle, "BOTTOMLEFT", 0, -16)
    generalHeader:SetText("General")

    local appearanceHeader = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    appearanceHeader:SetPoint("TOPLEFT", generalHeader, "TOPLEFT", COLUMN_OFFSET, 0)
    appearanceHeader:SetText("Appearance")

    -- General: checkboxes -----------------------------------------------------
    local checkboxes = {}
    local function addCheckbox(label, getValue, setValue)
        local checkbox = createCheckbox(panel, label, getValue, setValue)
        local anchor = checkboxes[#checkboxes]
        if anchor then
            checkbox:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -2)
        else
            checkbox:SetPoint("TOPLEFT", generalHeader, "BOTTOMLEFT", -4, -6)
        end
        checkboxes[#checkboxes + 1] = checkbox
        return checkbox
    end

    local function setting(key)
        return function() return GroupPingDB[key] end, function(value)
            GroupPingDB[key] = value
            refresh(true)
        end
    end

    -- Labels kept short so they don't run into the Appearance column.
    addCheckbox("Ring around VIPs in your group", setting("showGlow"))
    addCheckbox("Arrow pointing to VIPs in your group", setting("showArrows"))
    addCheckbox("Chat alert when a VIP comes online", setting("alerts"))
    addCheckbox("Stack portraits vertically",
        function() return GroupPingDB.layout == "vertical" end,
        function(value)
            GroupPingDB.layout = value and "vertical" or "horizontal"
            refresh(true)
        end)
    addCheckbox("Lock tracker position", setting("locked"))

    local reset = createPanelButton(panel, "Reset position", 120, resetPosition)
    reset:SetPoint("TOPLEFT", checkboxes[#checkboxes], "BOTTOMLEFT", 4, -8)

    -- Sizes and glow (label + value with -/+ buttons) ------------------------
    local steppers = {}
    local lastLabel

    local function addStepper(label, key, minValue, maxValue, step, formatValue, onChange)
        local text = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
        if lastLabel then
            text:SetPoint("TOPLEFT", lastLabel, "BOTTOMLEFT", 0, -16)
        else
            text:SetPoint("TOPLEFT", appearanceHeader, "BOTTOMLEFT", 0, -16)
        end
        lastLabel = text

        local function update()
            text:SetText(label .. ": " .. formatValue(GroupPingDB[key]))
        end

        local function change(direction)
            local value = (GroupPingDB[key] or minValue) + direction * step
            value = math.floor(value / step + 0.5) * step -- avoid float drift
            GroupPingDB[key] = math.max(minValue, math.min(maxValue, value))
            onChange()
            update()
        end

        local smaller = createPanelButton(panel, "-", 26, function() change(-1) end)
        smaller:SetPoint("LEFT", text, "LEFT", LABEL_WIDTH, 0)
        local larger = createPanelButton(panel, "+", 26, function() change(1) end)
        larger:SetPoint("LEFT", smaller, "RIGHT", 4, 0)

        steppers[#steppers + 1] = update
        return larger
    end

    local function percent(value)
        return string.format("%d%%", math.floor((value or 0) * 100 + 0.5))
    end
    local function pixels(value)
        return string.format("%d px", value or 0)
    end

    addStepper("Tracker size", "scale", MIN_SCALE, MAX_SCALE, SCALE_STEP, percent, placeTracker)
    addStepper("Arrow size", "arrowSize", 8, 40, 2, pixels, applyAppearance)
    addStepper("Ring thickness", "ringSize", 1, 8, 1, pixels, applyAppearance)
    addStepper("Glow intensity", "glowIntensity", 0, 2, 0.1, percent, applyAppearance)

    -- Ring color ----------------------------------------------------------------
    local colorLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    colorLabel:SetPoint("TOPLEFT", lastLabel, "BOTTOMLEFT", 0, -16)
    colorLabel:SetText("Ring color:")

    local swatch = CreateFrame("Button", nil, panel)
    swatch:SetSize(22, 22)
    swatch:SetPoint("LEFT", colorLabel, "LEFT", LABEL_WIDTH, 0)
    local swatchBorder = swatch:CreateTexture(nil, "BACKGROUND")
    swatchBorder:SetAllPoints()
    if swatchBorder.SetColorTexture then
        swatchBorder:SetColorTexture(1, 1, 1, 1)
    else
        swatchBorder:SetTexture(1, 1, 1, 1)
    end
    local swatchColor = swatch:CreateTexture(nil, "ARTWORK")
    swatchColor:SetPoint("TOPLEFT", 2, -2)
    swatchColor:SetPoint("BOTTOMRIGHT", -2, 2)
    if swatchColor.SetColorTexture then
        swatchColor:SetColorTexture(1, 1, 1, 1)
    else
        swatchColor:SetTexture(1, 1, 1, 1)
    end

    local function updateSwatch()
        local color = GroupPingDB.ringColor
        swatchColor:SetVertexColor(color[1], color[2], color[3])
    end

    local function setRingColor(r, g, b)
        GroupPingDB.ringColor = { r, g, b }
        updateSwatch()
        applyAppearance()
    end

    swatch:SetScript("OnClick", function()
        local old = GroupPingDB.ringColor
        local r, g, b = old[1], old[2], old[3]
        local function onPick()
            setRingColor(ColorPickerFrame:GetColorRGB())
        end
        local function onCancel()
            setRingColor(r, g, b)
        end

        if ColorPickerFrame.SetupColorPickerAndShow then
            ColorPickerFrame:SetupColorPickerAndShow({
                r = r, g = g, b = b,
                hasOpacity = false,
                swatchFunc = onPick,
                cancelFunc = onCancel,
            })
        else
            -- Older color picker API.
            ColorPickerFrame.func = nil
            ColorPickerFrame.hasOpacity = false
            ColorPickerFrame.opacityFunc = nil
            ColorPickerFrame.previousValues = { r = r, g = g, b = b }
            ColorPickerFrame:SetColorRGB(r, g, b)
            ColorPickerFrame.func = onPick
            ColorPickerFrame.cancelFunc = onCancel
            if ShowUIPanel then
                ShowUIPanel(ColorPickerFrame)
            else
                ColorPickerFrame:Show()
            end
        end
    end)
    swatch:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Click to choose the ring color")
        GameTooltip:Show()
    end)
    swatch:SetScript("OnLeave", GameTooltip_Hide)

    local defaultColor = createPanelButton(panel, "Default", 70, function()
        setRingColor(0.25, 0.6, 1)
    end)
    defaultColor:SetPoint("LEFT", swatch, "RIGHT", 8, 0)

    -- Watched friends (full width, below the taller left column) --------------
    local listHeader = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    listHeader:SetPoint("LEFT", generalHeader, "LEFT", 0, 0)
    listHeader:SetPoint("TOP", reset, "BOTTOM", 0, -20)
    listHeader:SetText("Watched friends")

    local input = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
    input:SetSize(220, 20)
    input:SetAutoFocus(false)
    input:SetPoint("TOPLEFT", listHeader, "BOTTOMLEFT", 8, -8)

    local function submit()
        if addWatched(input:GetText()) then
            input:SetText("")
        end
        input:ClearFocus()
    end
    input:SetScript("OnEnterPressed", submit)
    input:SetScript("OnEscapePressed", input.ClearFocus)

    local addButton = createPanelButton(panel, "Add", 70, submit)
    addButton:SetPoint("LEFT", input, "RIGHT", 6, 0)

    local hint = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    hint:SetPoint("LEFT", addButton, "RIGHT", 8, 0)
    hint:SetText("Character name or BattleTag (Name or Name#1234)")

    local scrollFrame = CreateFrame("ScrollFrame", nil, panel, "UIPanelScrollFrameTemplate")
    scrollFrame:SetPoint("TOPLEFT", input, "BOTTOMLEFT", -8, -10)
    scrollFrame:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -32, 16)

    local content = CreateFrame("Frame", nil, scrollFrame)
    content:SetSize(400, 1)
    scrollFrame:SetScrollChild(content)
    scrollFrame:SetScript("OnSizeChanged", function(_, width)
        content:SetWidth(width)
    end)

    local emptyText = content:CreateFontString(nil, "ARTWORK", "GameFontDisable")
    emptyText:SetPoint("TOPLEFT", 4, -4)
    emptyText:SetText("No friends are being watched yet.")

    local rows = {}
    local ROW_HEIGHT = 24

    local function getRow(index)
        if rows[index] then
            return rows[index]
        end
        local row = CreateFrame("Frame", nil, content)
        row:SetHeight(ROW_HEIGHT)
        row:SetPoint("TOPLEFT", 0, -(index - 1) * ROW_HEIGHT)
        row:SetPoint("RIGHT", content, "RIGHT", 0, 0)

        row.name = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
        row.name:SetPoint("LEFT", 4, 0)
        row.name:SetWidth(200)
        row.name:SetJustifyH("LEFT")

        row.status = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
        row.status:SetPoint("LEFT", row.name, "RIGHT", 8, 0)
        row.status:SetJustifyH("LEFT")

        row.remove = createPanelButton(row, "Remove", 80, function(self)
            removeWatched(self:GetParent().watchName)
        end)
        row.remove:SetPoint("RIGHT", row, "RIGHT", -4, 0)

        rows[index] = row
        return row
    end

    panel.refreshList = function(statuses)
        statuses = statuses or getFriendStatuses()
        local entries = {}
        for key, character in pairs(getWatchedNames()) do
            entries[#entries + 1] = { key = key, character = character }
        end
        table.sort(entries, function(left, right)
            return left.character.name:lower() < right.character.name:lower()
        end)

        for index, entry in ipairs(entries) do
            local row = getRow(index)
            local friend = statuses[entry.key]
            row.watchName = entry.character.name
            row.name:SetText(entry.character.name)
            if friend and friend.connected then
                local inGroup = friend.characterName and findGroupUnit(friend.characterName)
                row.status:SetText(inGroup and "In your group" or "Online")
                row.status:SetTextColor(inGroup and 0.4 or 0.2, inGroup and 0.75 or 1, inGroup and 1 or 0.2)
            elseif friend and friend.bnetOnline then
                row.status:SetText("Online in another game")
                row.status:SetTextColor(1, 0.82, 0)
            elseif friend then
                row.status:SetText("Offline")
                row.status:SetTextColor(0.6, 0.6, 0.6)
            else
                row.status:SetText("Not on your friends list")
                row.status:SetTextColor(1, 0.3, 0.3)
            end
            row:Show()
        end
        for index = #entries + 1, #rows do
            rows[index]:Hide()
        end

        emptyText:SetShown(#entries == 0)
        content:SetHeight(math.max(1, #entries * ROW_HEIGHT))
    end

    panel:SetScript("OnShow", function()
        for _, checkbox in ipairs(checkboxes) do
            checkbox.refreshValue()
        end
        for _, update in ipairs(steppers) do
            update()
        end
        updateSwatch()
        panel.refreshList()
    end)

    -- Register with whichever options UI this client has.
    if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
        optionsCategory = Settings.RegisterCanvasLayoutCategory(panel, OPTIONS_NAME)
        Settings.RegisterAddOnCategory(optionsCategory)
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(panel)
    end

    optionsPanel = panel
end

local function openOptions()
    if optionsCategory and Settings and Settings.OpenToCategory then
        local id = optionsCategory.GetID and optionsCategory:GetID() or optionsCategory.ID
        Settings.OpenToCategory(id)
    elseif InterfaceOptionsFrame_OpenToCategory and optionsPanel then
        -- Called twice: the first call can land on the wrong page in older clients.
        InterfaceOptionsFrame_OpenToCategory(optionsPanel)
        InterfaceOptionsFrame_OpenToCategory(optionsPanel)
    else
        print(PREFIX .. "This client has no AddOn options page. Use /vip help for commands.")
    end
end

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------

local function handleCommand(input)
    local command, argument = input:match("^(%S+)%s*(.-)$")
    command = command and command:lower() or "options"
    argument = trim(argument)

    if command == "add" and argument ~= "" then
        addWatched(argument)
    elseif command == "remove" and argument ~= "" then
        removeWatched(argument)
    elseif command == "reset" then
        resetPosition()
    elseif command == "list" or command == "status" then
        listCharacters()
    elseif command == "debug" and argument ~= "" then
        debugCharacter(argument)
    elseif command == "layout" and (argument == "horizontal" or argument == "vertical") then
        GroupPingDB.layout = argument
        refresh(true)
        print(PREFIX .. "Layout set to " .. argument .. ".")
    elseif command == "options" or command == "config" or command == "settings" then
        openOptions()
    else
        print("|cff33ff99VIP Friends Tracker commands:|r")
        print("/vip - open the options panel")
        print("/vip add <name> - watch a character friend, or a Battle.net friend by BattleTag (Name or Name#1234)")
        print("/vip remove <name> - stop watching someone")
        print("/vip list - show online and group status")
        print("/vip debug <name> - diagnose friend lookup and portrait data")
        print("/vip layout horizontal|vertical - choose portrait arrangement")
        print("/vip reset - move the tracker back to the center of the screen")
        print("Click a portrait to invite. Hold Shift and drag to move the tracker.")
    end
end

SLASH_VIPFRIENDSTRACKER1 = "/vip"
SLASH_VIPFRIENDSTRACKER2 = "/vipfriends"
SLASH_VIPFRIENDSTRACKER3 = "/vipfriendstracker"
SlashCmdList.VIPFRIENDSTRACKER = handleCommand

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local refreshEvents = {
    "FRIENDLIST_UPDATE",
    "GROUP_ROSTER_UPDATE",
    "BN_CONNECTED",
    "BN_DISCONNECTED",
    "BN_FRIEND_INFO_CHANGED",
    "BN_FRIEND_ACCOUNT_ONLINE",
    "BN_FRIEND_ACCOUNT_OFFLINE",
    "BN_FRIEND_LIST_SIZE_CHANGED",
}

frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
for _, event in ipairs(refreshEvents) do
    pcall(frame.RegisterEvent, frame, event) -- ignore events this client doesn't have
end

frame:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 == addonName then
            initDatabase()
            placeTracker()
            if not optionsPanel then
                createOptionsPanel()
            end
            frame:UnregisterEvent("ADDON_LOADED")
        end
    elseif event == "PLAYER_LOGIN" then
        if not GroupPingDB then
            initDatabase()
        end
        if not optionsPanel then
            createOptionsPanel()
        end
        placeTracker()
        if C_FriendList and C_FriendList.ShowFriends then
            C_FriendList.ShowFriends() -- ask the server for fresh friend data
        end
        refresh(true)
    elseif initialized then
        scheduleRefresh()
    end
end)
