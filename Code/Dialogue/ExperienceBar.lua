local _, addon = ...;

-- Experience bar along the bottom edge of the screen. Port of retail's StatusBar.lua (the "xp" data provider) and its
-- use in DialogueUI.lua. It shows while the parchment is open (Settings > UI > Quest > Experience Bar) and, with
-- "Always Show", all the time, so it can stand in for the game's own experience bar.
--
-- Same behaviour as retail: the fill eases to its new length in 2 s (inOutSine), a "+N XP" block fades in over the
-- gained piece, a level up fills the bar to the end and continues from zero in the new level, notches mark every 5%,
-- the tooltip follows the cursor.
--
-- Textures (Textures\Shared\, converted from retail's Art\Theme_Shared PNGs): StatusBar-Background 256x16,
-- StatusBar-Border 256x16, StatusBar-FillShort-Purple 32x16, StatusBar-ValueBlock-Purple 128x64, StatusBar-Notch 8x16.
-- Retail draws them with texture slice mode, 3.3.5a has none, so NineSlice builds the same from 9 textures.
-- Not ported: nothing is anchored to the bar (retail anchors its chat frame to it).

local L = addon.L;
local FontUtil = addon.FontUtil;
local NineSlice = addon.NineSlice;
local CallbackRegistry = addon.CallbackRegistry;

local CreateFrame = CreateFrame;
local UIParent = UIParent;
local UnitLevel = UnitLevel;
local UnitXP = UnitXP;
local UnitXPMax = UnitXPMax;
local GetCursorPosition = GetCursorPosition;
local InCombatLockdown = InCombatLockdown;
local cos = math.cos;
local floor = math.floor;
local max = math.max;
local min = math.min;
local pi = math.pi;

local FILE_PATH = "Interface\\AddOns\\DialogueUI\\Textures\\Shared\\";
local BACKGROUND_FILE = FILE_PATH .. "StatusBar-Background.blp";
local BORDER_FILE = FILE_PATH .. "StatusBar-Border.blp";
local FILL_FILE = FILE_PATH .. "StatusBar-FillShort-Purple.blp";
local NOTCH_FILE = FILE_PATH .. "StatusBar-Notch.blp";
local VALUE_BLOCK_FILE = FILE_PATH .. "StatusBar-ValueBlock-Purple.blp";

local BAR_HEIGHT = 8;
local BAR_OFFSET_Y = -2;                -- the border's lower edge is cut off by the screen edge
local NUM_COMPARTMENTS = 20;            -- 19 notches
local SLICE_MARGIN = 6;                 -- texels of the 256x16 / 32x16 textures
local SLICE_CORNER = 3;                 -- drawn corner: the 16 texel high art is squeezed into 8 units, as retail does
local FILL_DURATION = 2.0;
local FADE_OUT_DURATION = 0.15;
local BLOCK_OFFSET_Y = -2;              -- the "+N XP" block sits 2 units lower than retail's
local BLOCK_MIN_WIDTH = 24;             -- a smaller gain shows no "+N XP" block

-- Retail's EasingFunctions.inOutSine.
local function inOutSine(t, b, e, d)
    return -(e - b) / 2 * (cos(pi * t / d) - 1) + b
end

-- 3.3.5a has no BreakUpLargeNumbers.
local function BreakUpLargeNumbers(value)
    local text = tostring(floor(value));
    local count;
    repeat
        text, count = text:gsub("^(-?%d+)(%d%d%d)", "%1,%2");
    until count == 0;
    return text
end

-- One screen pixel in the units of `frame` (retail API.GetPixelForWidget; same resolution lookup as Settings.lua).
local function GetPixelSize(frame)
    local _, physHeight = string.match(GetCVar("gxResolution") or "", "(%d+)x(%d+)");
    physHeight = tonumber(physHeight);
    local scale = frame:GetEffectiveScale();
    if physHeight and physHeight > 0 and scale and scale > 0 then
        return 768 / physHeight / scale
    end
    return 0.71
end

-- GetMaxPlayerLevel is not in wow-docs (retail's code probes for it the same way), so it is looked up at run time.
-- Without it the bar only hides when the server reports no experience to gain.
local function IsCapped()
    local maxXP = UnitXPMax("player");
    if not maxXP or maxXP <= 0 then
        return true
    end
    local cap = GetMaxPlayerLevel and GetMaxPlayerLevel();
    return cap ~= nil and UnitLevel("player") >= cap
end


---------------------------------------------------------------------------
-- Frames
---------------------------------------------------------------------------

-- Under UIRoot, so the bar stays when Hide UI hides UIParent. The holder takes it away when UIParent is hidden by
-- anything else (Alt+Z), apart from the bar's own shown state and fade.
local holder = CreateFrame("Frame", nil, addon.UIRoot);
holder:SetAllPoints(addon.UIRoot);

local frame = CreateFrame("Frame", nil, holder);
frame:SetFrameStrata("BACKGROUND");     -- set before the children exist, they copy it
frame:SetHeight(BAR_HEIGHT);
frame:SetPoint("BOTTOMLEFT", addon.UIRoot, "BOTTOMLEFT", 0, BAR_OFFSET_Y);
frame:SetPoint("BOTTOMRIGHT", addon.UIRoot, "BOTTOMRIGHT", 0, BAR_OFFSET_Y);
frame:EnableMouse(true);
frame:SetAlpha(0);
frame:Hide();

local baseLevel = frame:GetFrameLevel();

local background = NineSlice:Create(frame, BACKGROUND_FILE, {256, 16}, SLICE_MARGIN, SLICE_CORNER, "BACKGROUND");
for i = 1, #background do
    background[i]:SetAlpha(0.5);
end

-- The fill is a frame of its own: its width changes and its 9 textures follow.
local fill = CreateFrame("Frame", nil, frame);
fill:SetFrameLevel(baseLevel + 1);
fill:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0);
fill:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0);
fill:SetWidth(1);
NineSlice:Create(fill, FILL_FILE, {32, 16}, SLICE_MARGIN, SLICE_CORNER, "ARTWORK");

-- Glowing edge at the end of the fill.
local surface = fill:CreateTexture(nil, "OVERLAY");
surface:SetHeight(6);
surface:SetWidth(48);
surface:SetTexture(1, 1, 1, 1);
surface:SetGradientAlpha("HORIZONTAL", 1, 0.5, 1, 0, 1, 0.5, 1, 0.5);
surface:SetBlendMode("ADD");
surface:SetPoint("RIGHT", fill, "RIGHT", 0, 0);

-- Border and notches above the fill.
local overlay = CreateFrame("Frame", nil, frame);
overlay:SetFrameLevel(baseLevel + 2);
overlay:SetAllPoints(frame);
local border = NineSlice:Create(overlay, BORDER_FILE, {256, 16}, SLICE_MARGIN, SLICE_CORNER, "OVERLAY");
NineSlice:SetVertexColor(border, 0.25, 0.25, 0.25);

local notches = {};
for i = 1, NUM_COMPARTMENTS - 1 do
    local notch = overlay:CreateTexture(nil, "OVERLAY");
    notch:SetTexture(NOTCH_FILE);
    notch:SetVertexColor(0.25, 0.25, 0.25);
    notches[i] = notch;
end

-- "+N XP" over the piece that was just gained.
local valueBlock = CreateFrame("Frame", nil, frame);
valueBlock:SetFrameLevel(baseLevel + 3);
valueBlock:SetHeight(32);
valueBlock:Hide();
NineSlice:Create(valueBlock, VALUE_BLOCK_FILE, {128, 64}, 8, 8, "OVERLAY");
valueBlock.Text = valueBlock:CreateFontString(nil, "OVERLAY");
valueBlock.Text:SetFontObject(FontUtil:GetOutlinedFont("DUI335_ExpBarValue", 12, {0.8, 0.8, 0.8}));
valueBlock.Text:SetJustifyH("CENTER");
valueBlock.Text:SetPoint("CENTER", valueBlock, "CENTER", 0, 2);

local tooltip;      -- created on first hover


---------------------------------------------------------------------------
-- Bar state
---------------------------------------------------------------------------

local bar = {
    progress = 0,       -- drawn fill, 0 to 1
    width = 0,
    xp = nil,           -- experience the bar shows or is animating to
    maxXP = nil,
};

local function UpdateNotches()
    local width = bar.width;
    if width <= 0 then
        return
    end
    local lineWidth = 4 * GetPixelSize(frame);
    local height = BAR_HEIGHT - 2;
    local offset = width / NUM_COMPARTMENTS;
    for i = 1, #notches do
        local notch = notches[i];
        notch:SetWidth(lineWidth);
        notch:SetHeight(height);
        notch:ClearAllPoints();
        notch:SetPoint("CENTER", frame, "LEFT", i * offset, 0);
    end
end

local function SetBarWidthByPercentage(a)
    if a <= 0 then
        a = 0;
        fill:Hide();
    else
        if a > 1 then
            a = 1;
        end
        fill:Show();
        fill:SetWidth(max(bar.width * a, 0.1));
    end
    bar.progress = a;
end

local function StopAnimation()
    bar.animating = false;
    frame:SetScript("OnUpdate", nil);
    valueBlock:Hide();
    valueBlock:SetScript("OnUpdate", nil);
end

-- toRatio is above 1 when the fill has to pass the end of the bar (level up) and continue from zero.
local function AnimFill_OnUpdate(_, elapsed)
    bar.t = bar.t + elapsed;
    local ratio = inOutSine(bar.t, bar.fromRatio, bar.toRatio, FILL_DURATION);

    if bar.t >= FILL_DURATION then
        bar.animating = false;
        frame:SetScript("OnUpdate", nil);
        ratio = bar.toRatio;
    end

    if bar.wraps and ratio >= 1 then
        ratio = ratio - 1;
        bar.crossed = true;
    end

    SetBarWidthByPercentage(ratio);
end

local function CrossFade_OnUpdate(self, elapsed)
    if self.t <= 1.0 then
        self.alpha = self.alpha + 10 * elapsed;
        if self.alpha > 1 then
            self.alpha = 1;
            self.t = self.t + elapsed;
        end
    else
        self.alpha = self.alpha - 1 * elapsed;
        if self.alpha <= 0 then
            self.alpha = 0;
            self:SetScript("OnUpdate", nil);
            self:Hide();
        end
    end
    self:SetAlpha(self.alpha);
end

-- The "+N XP" block, from startRatio over the length of the gain.
local function ShowGain(gain, startRatio, blockWidth)
    if blockWidth > BLOCK_MIN_WIDTH then
        valueBlock:SetWidth(blockWidth);
        valueBlock:ClearAllPoints();
        valueBlock:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", startRatio * bar.width, BLOCK_OFFSET_Y);
        valueBlock.Text:SetText(L["Format Gained XP"]:format(gain));
        valueBlock.t = 0;
        valueBlock.alpha = 0;
        valueBlock:SetAlpha(0);
        valueBlock:SetScript("OnUpdate", CrossFade_OnUpdate);
        valueBlock:Show();
    else
        valueBlock:Hide();
        valueBlock:SetScript("OnUpdate", nil);
    end
end

-- Jump to the current experience.
local function Snap()
    local currentXP, maxXP = UnitXP("player"), UnitXPMax("player");
    StopAnimation();
    if currentXP and maxXP and maxXP > 0 then
        bar.xp, bar.maxXP = currentXP, maxXP;
        SetBarWidthByPercentage(currentXP / maxXP);
    else
        bar.xp, bar.maxXP = nil, nil;
        SetBarWidthByPercentage(0);
    end
end

-- Animate to the current experience if it differs from the shown one. It is compared with the game's values rather
-- than added up from events: at a level up UnitXP and UnitXPMax may still be the old ones when the events fire.
local function Sync()
    local currentXP, maxXP = UnitXP("player"), UnitXPMax("player");
    if not (currentXP and maxXP and maxXP > 0) then
        return
    end
    local oldXP, oldMax = bar.xp, bar.maxXP;
    if not oldXP then
        Snap();
        return
    end
    if currentXP == oldXP and maxXP == oldMax then
        return
    end

    -- Experience only drops, and its maximum only changes, with a new level.
    local levelUp = maxXP ~= oldMax or currentXP < oldXP;
    local gain = levelUp and (oldMax - oldXP + currentXP) or (currentXP - oldXP);
    if gain > 0 then
        ShowGain(gain, oldXP / oldMax, bar.width * gain / oldMax);
    end

    -- A level up that the running animation has not reached the end of the bar for is still to be played.
    bar.wraps = levelUp or (bar.animating and bar.wraps and not bar.crossed);
    bar.crossed = false;
    bar.xp, bar.maxXP = currentXP, maxXP;
    bar.fromRatio = bar.progress;
    bar.toRatio = currentXP / maxXP + (bar.wraps and 1 or 0);
    bar.t = 0;
    bar.animating = true;
    frame:SetScript("OnUpdate", AnimFill_OnUpdate);
end

frame:SetScript("OnSizeChanged", function(_, width)
    bar.width = width;
    SetBarWidthByPercentage(bar.progress);
    UpdateNotches();
end);

-- Defined below.
local HideTooltip;

-- Ours replaces the other experience bars: only one shows. They are hidden, so nothing is left to hover whatever
-- DragonUI does with alpha and mouse. Their own code shows them again (XP changes, zoning, settings), which a hook
-- on Show undoes at once. DragonUI creates its bar late, so new frames are looked for every frame while ours shows.
local REPLACED_BARS = {
    "MainMenuExpBar",       -- the game's
    "DragonUI_XPBar",       -- DragonUI's
    "ExhaustionTick",       -- the rested mark, which is not always a child of the bar it sits on
};
local replacing = false;
local wantsShown = {};      -- frame -> whether its owner wants it shown, so whether to show it again
local hooked = {};
local hidingOther = false;  -- tells our own Hide from the owner's

local function HideOther(other)
    -- A protected frame cannot be hidden in combat: the next check tries again.
    if other:IsShown() and not (InCombatLockdown() and other:IsProtected()) then
        hidingOther = true;
        other:Hide();
        hidingOther = false;
    end
end

local function OnOtherShow(other)
    if replacing then
        wantsShown[other] = true;
        HideOther(other);
    end
end

local function OnOtherHide(other)
    if replacing and not hidingOther then
        wantsShown[other] = false;      -- e.g. DragonUI at the level cap
    end
end

local function HideOtherBars()
    replacing = true;
    for i = 1, #REPLACED_BARS do
        local other = _G[REPLACED_BARS[i]];
        if other then
            if not hooked[other] then
                hooked[other] = true;
                hooksecurefunc(other, "Show", OnOtherShow);
                hooksecurefunc(other, "Hide", OnOtherHide);
            end
            if wantsShown[other] == nil then
                wantsShown[other] = other:IsShown() and true or false;
            end
            HideOther(other);
        end
    end
end

local function RestoreOtherBars()
    replacing = false;
    for other, shown in pairs(wantsShown) do
        if shown and not (InCombatLockdown() and other:IsProtected()) then
            other:Show();
        end
        wantsShown[other] = nil;
    end
end

-- Defined below.
local CheckCap;

-- A child of ours, so it runs only while the bar shows.
local watcher = CreateFrame("Frame", nil, frame);
watcher:SetScript("OnUpdate", function()
    HideOtherBars();
    Sync();
    CheckCap();
end);

frame:SetScript("OnShow", function()
    Snap();         -- the experience may have changed, or an animation been cut off, while Alt+Z had the bar hidden
    HideOtherBars();
end);

frame:SetScript("OnHide", function()
    StopAnimation();
    HideTooltip();
    RestoreOtherBars();
end);


---------------------------------------------------------------------------
-- Tooltip
---------------------------------------------------------------------------

local function FollowCursor()
    local x, y = GetCursorPosition();
    local scale = addon.UIRoot:GetEffectiveScale();
    tooltip.frame:ClearAllPoints();
    tooltip.frame:SetPoint("BOTTOMLEFT", addon.UIRoot, "BOTTOMLEFT", x / scale + 12, y / scale + 12);
end

-- Retail anchors the tooltip to the cursor. A separate frame moves it: the bar's own OnUpdate runs the fill animation.
local cursorDriver = CreateFrame("Frame", nil, addon.UIRoot);
local function CursorDriver_OnUpdate()
    FollowCursor();
end

frame:SetScript("OnEnter", function()
    if not UnitXP("player") then
        return
    end
    tooltip = tooltip or addon.CreateTooltipFrame();
    tooltip:Hide();
    tooltip:Clear();

    local level, currentXP, maxXP = UnitLevel("player"), UnitXP("player"), UnitXPMax("player");
    local percentage = (maxXP > 0) and floor(currentXP / maxXP * 100 + 0.5) or 0;
    tooltip:AddLine(L["Format Unit Level"]:format(level), 1, 1, 1);
    tooltip:AddLine(L["Format Player XP"]:format(currentXP, maxXP, percentage), 1, 1, 1);
    local diff = maxXP - currentXP;
    if diff > 0 then
        tooltip:AddLine(L["To Next Level Label"] .. ": |cffffffff" .. BreakUpLargeNumbers(diff) .. "|r", 1, 0.82, 0);
    end
    tooltip:Show();
    FollowCursor();
    cursorDriver:SetScript("OnUpdate", CursorDriver_OnUpdate);
end);

HideTooltip = function()
    cursorDriver:SetScript("OnUpdate", nil);
    if tooltip then
        tooltip:Hide();
    end
end
frame:SetScript("OnLeave", HideTooltip);


---------------------------------------------------------------------------
-- Showing
---------------------------------------------------------------------------

local ExperienceBar = {};
addon.ExperienceBar = ExperienceBar;

local controller = CreateFrame("Frame", nil, addon.UIRoot);     -- always shown: events and the fade run here
local parchmentShown = false;
local ready = false;            -- the player's experience is known (not at file load)
local fadeTarget = 0;
local fadeSpeed = 4;

local function Fade_OnUpdate(_, elapsed)
    local alpha = frame:GetAlpha();
    if fadeTarget > alpha then
        alpha = min(alpha + fadeSpeed * elapsed, 1);
    else
        alpha = max(alpha - fadeSpeed * elapsed, 0);
    end
    frame:SetAlpha(alpha);
    if alpha == fadeTarget then
        controller:SetScript("OnUpdate", nil);
        if alpha == 0 then
            frame:Hide();
        end
    end
end

-- The parchment closes at once, but the experience of the quest arrives a moment later and its animation takes
-- seconds. The bar stays for LINGER_TIME after the close, and while an animation runs, so it can play to the end.
local LINGER_TIME = 3;
local lingerLeft = 0;
local lingerDriver = CreateFrame("Frame", nil, addon.UIRoot);

local function Linger_OnUpdate(self, elapsed)
    if parchmentShown then
        return      -- the countdown starts when it closes
    end
    if bar.animating or valueBlock:IsShown() then
        lingerLeft = max(lingerLeft, 1);        -- one more second after the animation ends
    else
        lingerLeft = lingerLeft - elapsed;
    end
    if lingerLeft <= 0 then
        lingerLeft = 0;
        self:SetScript("OnUpdate", nil);
        ExperienceBar:Refresh();
    end
end

local function ShouldShow()
    return ready
        and addon.GetDBBool("ShowEXPBar")
        and (parchmentShown or lingerLeft > 0 or addon.GetDBBool("ShowEXPBarAlways"))
        and not IsCapped()
end

function ExperienceBar:Refresh()
    if ShouldShow() then
        if not frame:IsShown() then
            local width = frame:GetWidth();
            if width and width > 0 then
                bar.width = width;      -- OnSizeChanged may not have run yet
            end
            Snap();
            frame:SetAlpha(0);
            frame:Show();
            UpdateNotches();
        end
        if fadeTarget ~= 1 then
            fadeTarget = 1;
            -- Fades in as fast as the parchment opens.
            local duration = addon.GetDBValue("OpenAnimationDuration") or 0.25;
            fadeSpeed = (duration > 0) and (1 / duration) or 1000;
            controller:SetScript("OnUpdate", Fade_OnUpdate);
        end
    elseif frame:IsShown() and fadeTarget == 1 then
        fadeTarget = 0;
        fadeSpeed = 1 / FADE_OUT_DURATION;
        controller:SetScript("OnUpdate", Fade_OnUpdate);
    end
end

function ExperienceBar:IsShown()
    return frame:IsShown()
end

-- A frame of its own: the hidden holder gets no OnUpdate, and the controller's is the fade's.
local visibilityDriver = CreateFrame("Frame", nil, addon.UIRoot);
visibilityDriver:SetScript("OnUpdate", function()
    local hiddenByUs = addon.UIParentFadeHelper:IsHidingUI();
    if hiddenByUs or UIParent:IsShown() then
        holder:Show();
    else
        holder:Hide();
    end
end);

-- The fill follows the experience by itself (Sync). The events are for showing and hiding: the level cap, and a bar
-- that could not show because the experience was not known yet.
controller:RegisterEvent("PLAYER_ENTERING_WORLD");
controller:RegisterEvent("PLAYER_XP_UPDATE");
controller:RegisterEvent("PLAYER_LEVEL_UP");
controller:SetScript("OnEvent", function()
    ExperienceBar:Refresh();
end);

-- UnitLevel may still be the old one when PLAYER_LEVEL_UP fires, so the cap is also checked while the bar shows.
CheckCap = function()
    if fadeTarget == 1 and IsCapped() then
        ExperienceBar:Refresh();
    end
end

CallbackRegistry:Register("PLAYER_ENTERING_WORLD", function()
    ready = true;
    ExperienceBar:Refresh();
end);

CallbackRegistry:Register("ParchmentShown", function()
    parchmentShown = true;
    lingerLeft = 0;
    lingerDriver:SetScript("OnUpdate", nil);
    ExperienceBar:Refresh();
end);

CallbackRegistry:Register("ParchmentHidden", function()
    parchmentShown = false;
    if frame:IsShown() then
        lingerLeft = LINGER_TIME;
        lingerDriver:SetScript("OnUpdate", Linger_OnUpdate);
    end
    ExperienceBar:Refresh();
end);

CallbackRegistry:Register("SettingChanged.ShowEXPBar", function()
    ExperienceBar:Refresh();
end);

CallbackRegistry:Register("SettingChanged.ShowEXPBarAlways", function()
    ExperienceBar:Refresh();
end);
