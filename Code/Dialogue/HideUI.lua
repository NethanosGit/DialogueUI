local _, addon = ...;

-- Settings > Hide UI: fades the game UI out when the dialogue opens and back in when it closes.
-- Port of FadeHelper in retail's Camera.lua. Retail ends the fade with SetGameUIShown(false/true); 3.3.5a has no such
-- call. Our own frames hang on addon.UIRoot, so they stay.
-- Sub-options (chat window, EXP bar, sparkles, unit names, Enhanced Mode) and camera movement are not ported.
--
-- The client draws no chat bubbles while UIParent is hidden, so NPC lines said during a quest turn-in had none.
-- UIParent itself therefore stays shown: its direct children are hidden instead and shown again afterwards.
-- Their OnHide/OnShow run just as they did when UIParent was hidden. Moving UIParent off screen does not work:
-- frames clamped to the screen would stay on it, invisible but clickable.

local CallbackRegistry = addon.CallbackRegistry;
local InCombatLockdown = InCombatLockdown;
local UIParent = UIParent;
local hooksecurefunc = hooksecurefunc;

-- Children of UIParent hidden by us, in order, and which of them are still ours to show again.
-- A frame that someone else hides while we hold it (HideUIPanel, a closed loot window...) stays hidden.
local heldFrames;
local heldSet = {};
local hookedHide = {};
local hidingByUs = false;
local pendingProtected;     -- protected frames that could not be shown in combat
local PendingFrame = CreateFrame("Frame", nil, addon.UIRoot);   -- not a child of UIParent: we hide those

-- The game's red error text ("Inventory is full") is a child of UIParent. It stays shown above the parchment,
-- so a refused accept or turn-in still says why.
local errorsStrata;             -- its own strata, while we have it

local function OnChildHideCalled(frame)
    if not hidingByUs then
        heldSet[frame] = nil;
    end
end

-- The client's state drivers call Show several times a second on frames with a "visibility" driver, such as DragonUI's
-- four multi bars, which brought them back right after the fade. A hidden UIParent used to cover for that. Frames with
-- such a driver are noted as they get it; protected ones count too, in case theirs was set before we loaded.
-- Anything else shown during a conversation is meant to be seen.
local hasVisibilityDriver = {};

hooksecurefunc("RegisterStateDriver", function(frame, state)
    if state == "visibility" then
        hasVisibilityDriver[frame] = true;
    end
end);

hooksecurefunc("UnregisterStateDriver", function(frame, state)
    if state == "visibility" then
        hasVisibilityDriver[frame] = nil;
    end
end);

local function OnChildShowCalled(frame)
    if heldSet[frame] and (hasVisibilityDriver[frame] or frame:IsProtected()) and not InCombatLockdown() then
        hidingByUs = true;
        frame:Hide();
        hidingByUs = false;
    end
end

local function HideChildren()
    heldFrames = {};
    local children = { UIParent:GetChildren() };
    if UIErrorsFrame and not errorsStrata then
        errorsStrata = UIErrorsFrame:GetFrameStrata();
        UIErrorsFrame:SetFrameStrata("DIALOG");
    end
    for _, frame in ipairs(children) do
        if frame:IsShown() and frame ~= UIErrorsFrame then
            if not hookedHide[frame] then
                hookedHide[frame] = true;
                hooksecurefunc(frame, "Hide", OnChildHideCalled);
                hooksecurefunc(frame, "Show", OnChildShowCalled);
            end
            hidingByUs = true;
            frame:Hide();
            hidingByUs = false;
            heldFrames[#heldFrames + 1] = frame;
            -- A tooltip shown again would show stale lines.
            if frame:GetObjectType() ~= "GameTooltip" then
                heldSet[frame] = true;
            end
        end
    end
end

-- Unlike UIParent, protected children (action bars) cannot be shown in combat. The UI is brought back on
-- PLAYER_REGEN_DISABLED (see FadeHelper); anything still missed is shown when combat ends.
PendingFrame:SetScript("OnEvent", function(self)
    self:UnregisterEvent("PLAYER_REGEN_ENABLED");
    local list = pendingProtected;
    pendingProtected = nil;
    if list then
        for _, frame in ipairs(list) do
            frame:Show();
        end
    end
end);

local function ShowChildren()
    local list = heldFrames;
    heldFrames = nil;
    if errorsStrata then
        UIErrorsFrame:SetFrameStrata(errorsStrata);
        errorsStrata = nil;
    end
    if not list then return end;

    local inCombat = InCombatLockdown();
    for _, frame in ipairs(list) do
        if heldSet[frame] then
            heldSet[frame] = nil;
            if inCombat and frame:IsProtected() then
                pendingProtected = pendingProtected or {};
                pendingProtected[#pendingProtected + 1] = frame;
            else
                frame:Show();
            end
        end
    end
    if pendingProtected then
        PendingFrame:RegisterEvent("PLAYER_REGEN_ENABLED");
    end
end

local FADE_OUT_SPEED = 2;       -- alpha per second (retail: 0.5 s)
local FADE_IN_SPEED = 4;        -- (retail: 0.25 s)
local UPDATE_INTERVAL = 1/30;

local HIDE_UI = false;
local HIDE_UI_BOOK = false;         -- the Readables setting

-- Under UIRoot: a frame under UIParent would be hidden with the game UI and stop running OnUpdate.
local FadeHelper = CreateFrame("Frame", nil, addon.UIRoot);
addon.UIParentFadeHelper = FadeHelper;

-- The UI is never hidden in combat (retail does the same). It cannot be shown in combat either (some children are
-- protected), so it is brought back on PLAYER_REGEN_DISABLED, which fires just before the lockdown.
-- A UIParent that is already hidden (Alt+Z) stays the player's.
local function HideUIParent()
    if UIParent:IsShown() and not heldFrames then
        HideChildren();
    end
end

local function ShowUIParent(state)
    if state then
        ShowChildren();
        UIParent:Show();
    elseif not InCombatLockdown() then
        HideUIParent();
    end
end

-- True while the game UI is hidden by us, not by Alt+Z or the game.
function FadeHelper:IsHidingUI()
    return heldFrames ~= nil
end

function FadeHelper:RegisterInterruptEvents(state)
    -- Movies and cinematics need the UI back at once.
    if state then
        self:RegisterEvent("PLAY_MOVIE");
        self:RegisterEvent("CINEMATIC_START");
    else
        self:UnregisterEvent("PLAY_MOVIE");
        self:UnregisterEvent("CINEMATIC_START");
    end
end

function FadeHelper:HideUIParentInstantly()
    self:SetScript("OnUpdate", nil);
    self.t = 0;
    self.alpha = 0;

    if not InCombatLockdown() then
        self.fadeDelta = -1;
        UIParent:SetAlpha(1);       -- the alpha of the next Alt+Z or fade-in starts clean
        HideUIParent();
    end
end

function FadeHelper:ShowUIParentInstantly()
    self.fadeDelta = 1;         -- so the snap shows UIParent
    self:SnapToFadeResult();
end

-- Brings the UI back at once if we hid it or a fade is running. A UI hidden with Alt+Z is left alone.
function FadeHelper:RestoreIfHidden()
    if self.fadeDelta or self:IsHidingUI() then
        self:ShowUIParentInstantly();
    end
end

FadeHelper:SetScript("OnEvent", FadeHelper.RestoreIfHidden);

-- Listened to all the time, not only during a fade: the UI is needed as well when these come in the middle of a
-- conversation. PLAYER_REGEN_ENABLED is a safety net.
FadeHelper:RegisterEvent("PLAYER_REGEN_DISABLED");
FadeHelper:RegisterEvent("PLAYER_REGEN_ENABLED");
FadeHelper:RegisterEvent("READY_CHECK");
FadeHelper:RegisterEvent("LFG_PROPOSAL_SHOW");

-- The game's popups are children of UIParent. Some gossip options ask for a confirmation in one (dual talent
-- specialization), and without the UI the click would seem to do nothing. Also summons, party invites...
hooksecurefunc("StaticPopup_Show", function()
    FadeHelper:RestoreIfHidden();
end);

function FadeHelper:SnapToFadeResult(inCombat)
    self:SetScript("OnUpdate", nil);
    self.t = 0;
    self.alpha = 1;
    self:RegisterInterruptEvents(false);

    if self.fadeDelta then
        UIParent:SetAlpha(1);
        if self.fadeDelta > 0 then
            ShowUIParent(true);
        elseif not inCombat then
            ShowUIParent(false);
        end
        self.fadeDelta = nil;
    end
end

function FadeHelper:FadeIn_OnUpdate(elapsed)
    self.t = self.t + elapsed;
    if self.t >= UPDATE_INTERVAL then
        self.alpha = self.alpha + FADE_IN_SPEED * self.t;
        self.t = self.t - UPDATE_INTERVAL;
        if self.alpha >= 1 then
            self:SnapToFadeResult();
        else
            UIParent:SetAlpha(self.alpha);
        end
    end
end

function FadeHelper:FadeOut_OnUpdate(elapsed)
    self.t = self.t + elapsed;
    if self.t >= UPDATE_INTERVAL then
        self.alpha = self.alpha - FADE_OUT_SPEED * self.t;
        self.t = self.t - UPDATE_INTERVAL;
        if self.alpha <= 0 then
            self:SnapToFadeResult();
        else
            UIParent:SetAlpha(self.alpha);
        end
    end
end

-- forced: the caller has already checked its own setting (Readables).
function FadeHelper:FadeOutUI(forced)
    if not (HIDE_UI or forced) then return end;

    if self.fadeDelta == -1 or (not UIParent:IsShown()) or self:IsHidingUI() then
        return
    end
    self.fadeDelta = -1;

    local inCombat = InCombatLockdown();

    if inCombat then
        -- Nothing can be hidden in combat: leave the UI as it is.
        self:SnapToFadeResult(inCombat);
    else
        self.alpha = UIParent:GetAlpha();
        self.t = 0;
        self:RegisterInterruptEvents(true);
        self:SetScript("OnUpdate", self.FadeOut_OnUpdate);
    end
end

function FadeHelper:FadeInUI()
    if self.fadeDelta == 1 or not (self.fadeDelta or self:IsHidingUI()) then
        return      -- already on its way, or there is nothing of ours to bring back
    end
    self.fadeDelta = 1;

    local inCombat = InCombatLockdown();

    if inCombat or (UIParent:IsVisible() and not self:IsHidingUI()) then
        self:SnapToFadeResult(inCombat);
    else
        self.alpha = UIParent:GetAlpha();
        if self.alpha >= 0.999 then
            self.alpha = 0;
        end
        self.t = 0;
        UIParent:SetAlpha(self.alpha);
        ShowUIParent(true);
        self:RegisterInterruptEvents(true);
        self:SetScript("OnUpdate", self.FadeIn_OnUpdate);
    end
end


-- The dialogue appears: fade out. It goes away: fade in. The Move Position sample is only a layout aid, so the
-- game UI stays. Pages that replace each other keep the frame shown and so do not fade.
local function Dialogue_OnShow()
    if addon.DialogueUI:IsEditMode() then
        return
    end
    FadeHelper:FadeOutUI();
end

local function Dialogue_OnHide()
    if HIDE_UI_BOOK and addon.Book:IsShown() and not addon.Book:IsEditMode() then
        return      -- a readable is still open and keeps the UI hidden
    end
    FadeHelper:FadeInUI();
end

CallbackRegistry:Register("ParchmentShown", Dialogue_OnShow);
CallbackRegistry:Register("ParchmentHidden", Dialogue_OnHide);

-- Hide UI turned off or on from the Settings window while the dialogue is open: apply it at once.
CallbackRegistry:Register("SettingChanged.HideUI", function(dbValue, userInput)
    HIDE_UI = dbValue == true;
    if not userInput then
        return
    end
    if addon.DialogueUI.frame:IsShown() and not addon.DialogueUI:IsEditMode() then
        if HIDE_UI then
            FadeHelper:HideUIParentInstantly();
        else
            FadeHelper:ShowUIParentInstantly();
        end
    end
end);


-- Readables: the same fade, with its own setting (BookHideUI). The Move Position sample keeps the game UI.
local function Book_OnShow()
    if HIDE_UI_BOOK and not addon.Book:IsEditMode() then
        FadeHelper:FadeOutUI(true);
    end
end

local function Book_OnHide()
    if HIDE_UI_BOOK and not addon.DialogueUI.frame:IsShown() then
        FadeHelper:FadeInUI();      -- a dialogue that is still open keeps the UI hidden
    end
end

CallbackRegistry:Register("BookShown", Book_OnShow);
CallbackRegistry:Register("BookHidden", Book_OnHide);

CallbackRegistry:Register("SettingChanged.BookHideUI", function(dbValue, userInput)
    HIDE_UI_BOOK = dbValue == true;
    if not userInput then
        return
    end
    if addon.Book:IsShown() and not addon.Book:IsEditMode() and not addon.DialogueUI.frame:IsShown() then
        if HIDE_UI_BOOK then
            FadeHelper:HideUIParentInstantly();
        else
            FadeHelper:ShowUIParentInstantly();
        end
    end
end);
