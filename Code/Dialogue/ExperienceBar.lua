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
local BAR_OFFSET_Y = -1;                -- the border's lower edge is cut off by the screen edge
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

-- Shared with ReputationBar.lua, which looks and behaves the same.
local StatusBarUtil = {
    inOutSine = inOutSine,
    BreakUpLargeNumbers = BreakUpLargeNumbers,
    GetPixelSize = GetPixelSize,
};
addon.StatusBarUtil = StatusBarUtil;

-- Ours replaces the other bars of its kind: only one shows. They are hidden, so nothing is left to hover whatever
-- DragonUI does with alpha and mouse. Their own code shows them again (XP changes, zoning, settings), which a hook
-- on Show undoes at once. DragonUI creates its bars late, so the names not found yet are looked for every frame while
-- ours shows (Check); a frame once found is followed by its hooks alone.
function StatusBarUtil.CreateReplacer(names)
    local replacing = false;
    local wantsShown = {};      -- frame -> whether its owner wants it shown, so whether to show it again
    local frames = {};          -- name -> frame, once it exists and is hooked
    local hidingOther = false;  -- tells our own Hide from the owner's
    local pending = false;      -- a protected frame could not be hidden in combat

    local function HideOther(other)
        if other:IsShown() then
            if InCombatLockdown() and other:IsProtected() then
                pending = true;     -- the next check tries again
            else
                hidingOther = true;
                other:Hide();
                hidingOther = false;
            end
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

    local function Find(name)
        local other = frames[name];
        if not other then
            other = _G[name];
            if other then
                frames[name] = other;
                hooksecurefunc(other, "Show", OnOtherShow);
                hooksecurefunc(other, "Hide", OnOtherHide);
            end
        end
        return other
    end

    local function Take(other)
        if wantsShown[other] == nil then
            wantsShown[other] = other:IsShown() and true or false;
        end
        HideOther(other);
    end

    local replacer = {};

    -- When ours shows.
    function replacer.Hide()
        replacing = true;
        pending = false;
        for i = 1, #names do
            local other = Find(names[i]);
            if other then
                Take(other);
            end
        end
    end

    -- Every frame while ours shows: frames created late, and hides refused in combat.
    function replacer.Check()
        for i = 1, #names do
            local name = names[i];
            if not frames[name] then
                local other = Find(name);
                if other then
                    Take(other);
                end
            end
        end
        if pending then
            pending = false;
            for other in pairs(wantsShown) do
                HideOther(other);
            end
        end
    end

    function replacer.Restore()
        replacing = false;
        pending = false;
        for other, shown in pairs(wantsShown) do
            if shown and not (InCombatLockdown() and other:IsProtected()) then
                other:Show();
            end
            wantsShown[other] = nil;
        end
    end

    return replacer
end

-- Parent of both bars. Under UIRoot, so they stay when Hide UI hides UIParent. The holder takes them away when
-- UIParent is hidden by anything else (Alt+Z), apart from their own shown state and fade.
local holder = CreateFrame("Frame", nil, addon.UIRoot);
holder:SetAllPoints(addon.UIRoot);
StatusBarUtil.holder = holder;

-- A frame of its own: the hidden holder gets no OnUpdate.
local visibilityDriver = CreateFrame("Frame", nil, addon.UIRoot);
visibilityDriver:SetScript("OnUpdate", function()
    local shown = addon.UIParentFadeHelper:IsHidingUI() or UIParent:IsShown();
    if shown then
        if not holder:IsShown() then
            holder:Show();
        end
    elseif holder:IsShown() then
        holder:Hide();
    end
end);

-- The "+N" block: fades in fast, stays a second, fades out.
function StatusBarUtil.CrossFade_OnUpdate(self, elapsed)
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

-- The hover text of the bar that animates, on one line at the left above the bars. One text for both bars, so they
-- never show at once: a bar that wants it while the other has it waits, and gets it when the other lets go (the
-- text fades out, then in with the new one). It sits above the top bar shown: the reputation bar when it shows, as
-- it sits on top, else the experience bar. Fades in 0.2 s.
local LABEL_FADE_SPEED = 5;
local LABEL_OFFSET_X, LABEL_OFFSET_Y = 8, 4;
StatusBarUtil.LABEL_SEPARATOR = "   ";

local labelFrame = CreateFrame("Frame", nil, holder);
labelFrame:SetFrameStrata("LOW");       -- above the bars and their "+N" blocks
labelFrame:SetWidth(1);
labelFrame:SetHeight(1);
labelFrame:SetAlpha(0);
labelFrame:Hide();
local labelText = labelFrame:CreateFontString(nil, "OVERLAY");
labelText:SetFontObject(FontUtil:GetOutlinedFont("DUI335_StatusBarLabel", 12, {1, 1, 1}));
labelText:SetJustifyH("LEFT");
labelText:SetPoint("BOTTOMLEFT", labelFrame, "BOTTOMLEFT", 0, 0);

local labelBars = {};           -- the bars in their order from the bottom up
local labelAnchor;
local wantedText = {};          -- bar -> the text it wants shown
local activeBar;                -- the bar whose text is, or is about to be, shown
local shownBar;                 -- the bar whose text is in the font string
local labelTarget = 0;

local function Label_OnUpdate(self, elapsed)
    local alpha = self:GetAlpha();
    if labelTarget > alpha then
        alpha = min(alpha + LABEL_FADE_SPEED * elapsed, 1);
    else
        alpha = max(alpha - LABEL_FADE_SPEED * elapsed, 0);
    end
    self:SetAlpha(alpha);
    if alpha == 0 and labelTarget == 0 and activeBar then
        -- Faded out to change bars: in again with the new text.
        shownBar = activeBar;
        labelText:SetText(wantedText[activeBar]);
        labelTarget = 1;
    elseif alpha == labelTarget then
        self:SetScript("OnUpdate", nil);
        if alpha == 0 then
            shownBar = nil;
            self:Hide();
        end
    end
end

local function RefreshLabel(instant)
    if activeBar then
        if shownBar == activeBar or labelFrame:GetAlpha() == 0 or instant then
            shownBar = activeBar;
            labelText:SetText(wantedText[activeBar]);
            labelTarget = 1;
            if instant then
                labelFrame:SetAlpha(0);
            end
        else
            labelTarget = 0;        -- the other bar's text fades out first
        end
    else
        labelTarget = 0;
        if instant then
            labelFrame:SetScript("OnUpdate", nil);
            labelFrame:SetAlpha(0);
            labelFrame:Hide();
            shownBar = nil;
            return
        end
    end
    if labelTarget == 1 or labelFrame:IsShown() then
        labelFrame:Show();
        labelFrame:SetScript("OnUpdate", Label_OnUpdate);
    end
end

-- Call when a bar shows or hides. Bars register from the bottom up.
function StatusBarUtil.UpdateLabelAnchor()
    local anchor;
    for i = #labelBars, 1, -1 do
        if labelBars[i]:IsShown() then
            anchor = labelBars[i];
            break
        end
    end
    if anchor and anchor ~= labelAnchor then
        labelAnchor = anchor;
        labelFrame:ClearAllPoints();
        labelFrame:SetPoint("BOTTOMLEFT", anchor, "TOPLEFT", LABEL_OFFSET_X, LABEL_OFFSET_Y);
    end
end

function StatusBarUtil.RegisterLabelBar(bar)
    labelBars[#labelBars + 1] = bar;
end

function StatusBarUtil.ShowLabel(bar, text)
    wantedText[bar] = text;
    activeBar = activeBar or bar;
    if activeBar == bar then
        StatusBarUtil.UpdateLabelAnchor();
        RefreshLabel();
    end
end

-- Fades out, or at once when the bar's animation was cut off. The other bar's text, if it waits, follows.
function StatusBarUtil.HideLabel(bar, instant)
    wantedText[bar] = nil;
    if activeBar ~= bar then
        return
    end
    activeBar = next(wantedText);
    RefreshLabel(instant);
end

function StatusBarUtil.IsLabelWanted(bar)
    return wantedText[bar] ~= nil
end

-- One tooltip for both bars, following the cursor as retail's does. A separate frame moves it: the bars' own
-- OnUpdate runs the fill animation. The owner keeps one bar from hiding the tooltip of the other.
local tooltip, tooltipOwner;
local cursorDriver = CreateFrame("Frame", nil, addon.UIRoot);

local function FollowCursor()
    local x, y = GetCursorPosition();
    local scale = addon.UIRoot:GetEffectiveScale();
    tooltip.frame:ClearAllPoints();
    tooltip.frame:SetPoint("BOTTOMLEFT", addon.UIRoot, "BOTTOMLEFT", x / scale + 12, y / scale + 12);
end

-- Returns the cleared tooltip to add lines to, then ShowTooltip.
function StatusBarUtil.BeginTooltip(owner)
    tooltip = tooltip or addon.CreateTooltipFrame();
    tooltip:Hide();
    tooltip:Clear();
    tooltipOwner = owner;
    return tooltip
end

function StatusBarUtil.ShowTooltip()
    tooltip:Show();
    FollowCursor();
    cursorDriver:SetScript("OnUpdate", FollowCursor);
end

function StatusBarUtil.HideTooltip(owner)
    if owner ~= tooltipOwner then
        return
    end
    tooltipOwner = nil;
    cursorDriver:SetScript("OnUpdate", nil);
    if tooltip then
        tooltip:Hide();
    end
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


-- Where the bar is, shown or not: the reputation bar sits on top of it, and "Show on Hover" looks for the cursor here.
local anchorFrame = CreateFrame("Frame", nil, holder);
anchorFrame:SetHeight(BAR_HEIGHT);
anchorFrame:SetPoint("BOTTOMLEFT", addon.UIRoot, "BOTTOMLEFT", 0, BAR_OFFSET_Y);
anchorFrame:SetPoint("BOTTOMRIGHT", addon.UIRoot, "BOTTOMRIGHT", 0, BAR_OFFSET_Y);

local frame = CreateFrame("Frame", nil, holder);
frame:SetFrameStrata("BACKGROUND");     -- set before the children exist, they copy it
frame:SetAllPoints(anchorFrame);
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

StatusBarUtil.RegisterLabelBar(frame);


---------------------------------------------------------------------------
-- Bar state
---------------------------------------------------------------------------

-- Made-up experience while /duibartest runs (StatusBarTest.lua): {level, xp, maxXP}. Everything that shows experience
-- reads it through these two.
local testValues;

local function GetXPValues()
    if testValues then
        return testValues.xp, testValues.maxXP
    end
    return UnitXP("player"), UnitXPMax("player")
end

local function GetLevel()
    return testValues and testValues.level or UnitLevel("player")
end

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
        if fill:IsShown() then
            fill:Hide();
        end
    else
        if a > 1 then
            a = 1;
        end
        if not fill:IsShown() then
            fill:Show();
        end
        fill:SetWidth(max(bar.width * a, 0.1));
    end
    bar.progress = a;
end

local function StopAnimation()
    bar.animating = false;
    frame:SetScript("OnUpdate", nil);
    valueBlock:Hide();
    valueBlock:SetScript("OnUpdate", nil);
    StatusBarUtil.HideLabel(frame, true);
end

-- The tooltip's level and experience on one line. The level is kept, as it may change a moment after the experience.
local labelLevel;
local function UpdateLabel()
    local level = GetLevel();
    local currentXP, maxXP = GetXPValues();
    if not (currentXP and maxXP and maxXP > 0) then
        return
    end
    labelLevel = level;
    StatusBarUtil.ShowLabel(frame, L["Format Unit Level"]:format(level) .. StatusBarUtil.LABEL_SEPARATOR
        .. L["Format Player XP"]:format(currentXP, maxXP, floor(currentXP / maxXP * 100 + 0.5)));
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

local CrossFade_OnUpdate = StatusBarUtil.CrossFade_OnUpdate;

-- The "+N XP" block, from startRatio over the length of the gain.
local function ShowGain(gain, startRatio, blockWidth)
    if blockWidth > BLOCK_MIN_WIDTH then
        valueBlock:SetWidth(blockWidth);
        valueBlock:ClearAllPoints();
        valueBlock:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", startRatio * bar.width, BLOCK_OFFSET_Y);
        bar.gainLeft = startRatio;
        bar.gainRight = min(1, startRatio + blockWidth / bar.width);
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
    local currentXP, maxXP = GetXPValues();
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
    local currentXP, maxXP = GetXPValues();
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
    UpdateLabel();
end

frame:SetScript("OnSizeChanged", function(_, width)
    bar.width = width;
    SetBarWidthByPercentage(bar.progress);
    UpdateNotches();
end);

-- Ours replaces the other experience bars: only one shows (see StatusBarUtil.CreateReplacer).
local replacer = StatusBarUtil.CreateReplacer({
    "MainMenuExpBar",       -- the game's
    "DragonUI_XPBar",       -- DragonUI's
    "ExhaustionTick",       -- the rested mark, which is not always a child of the bar it sits on
});

-- Defined below.
local CheckCap, NotifyPlacement;

-- UnitLevel may still be the old one when PLAYER_LEVEL_UP fires, so for a while after it the cap is checked every
-- frame while the bar shows.
local CAP_CHECK_TIME = 5;
local capCheckLeft = 0;

-- A child of ours, so it runs only while the bar shows.
local watcher = CreateFrame("Frame", nil, frame);
watcher:SetScript("OnUpdate", function(_, elapsed)
    replacer.Check();
    Sync();
    if StatusBarUtil.IsLabelWanted(frame) then
        if not bar.animating and not valueBlock:IsShown() then
            StatusBarUtil.HideLabel(frame);
        elseif GetLevel() ~= labelLevel then
            UpdateLabel();
        end
    end
    if capCheckLeft > 0 then
        capCheckLeft = capCheckLeft - elapsed;
        CheckCap();
    end
end);

-- Set when the bar comes up for a gain it was hidden for: it then starts from the experience it last showed.
local keepBaseline = false;

frame:SetScript("OnShow", function()
    if keepBaseline then
        keepBaseline = false;
    else
        Snap();     -- the experience may have changed, or an animation been cut off, while Alt+Z had the bar hidden
    end
    replacer.Hide();
    NotifyPlacement();
    StatusBarUtil.UpdateLabelAnchor();
end);

frame:SetScript("OnHide", function(self)
    StopAnimation();
    StatusBarUtil.HideTooltip(self);
    replacer.Restore();
    NotifyPlacement();
    StatusBarUtil.UpdateLabelAnchor();
end);


---------------------------------------------------------------------------
-- Tooltip
---------------------------------------------------------------------------

frame:SetScript("OnEnter", function(self)
    local level = GetLevel();
    local currentXP, maxXP = GetXPValues();
    if not currentXP then
        return
    end
    local tooltip = StatusBarUtil.BeginTooltip(self);
    local percentage = (maxXP > 0) and floor(currentXP / maxXP * 100 + 0.5) or 0;
    tooltip:AddLine(L["Format Unit Level"]:format(level), 1, 1, 1);
    tooltip:AddLine(L["Format Player XP"]:format(currentXP, maxXP, percentage), 1, 1, 1);
    local diff = maxXP - currentXP;
    if diff > 0 then
        tooltip:AddLine(L["To Next Level Label"] .. ": |cffffffff" .. BreakUpLargeNumbers(diff) .. "|r", 1, 0.82, 0);
    end
    StatusBarUtil.ShowTooltip();
end);

frame:SetScript("OnLeave", StatusBarUtil.HideTooltip);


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

-- Settings, read once when they change rather than every frame.
local showBar, showAlways, hoverMode = false, false, false;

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
    local repBar = addon.ReputationBar;
    if bar.animating or valueBlock:IsShown() or (repBar and repBar:IsBusy()) then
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

local HOVER_FADE = 0.3;     -- fade in and out of "Show on Hover"
local hovered = false;
local pendingPlay = false;      -- experience changed while the bar was hidden: it comes up and plays the gain

local function StartLinger()
    lingerLeft = LINGER_TIME;
    lingerDriver:SetScript("OnUpdate", Linger_OnUpdate);
end

-- "Show on Hover" (hoverMode) only has a say while the bar is idle: no conversation, no animation.
local function HoverZoneActive()
    return ready and showBar and hoverMode and not IsCapped()
end

local function ShouldShow()
    if testValues then
        return ready        -- /duibartest shows the bar whatever the settings and the level cap
    end
    return ready
        and showBar
        and (parchmentShown or lingerLeft > 0 or (showAlways and (not hoverMode or hovered)))
        and not IsCapped()
end

function ExperienceBar:Refresh()
    if ShouldShow() then
        if not frame:IsShown() then
            local width = frame:GetWidth();
            if width and width > 0 then
                bar.width = width;      -- OnSizeChanged may not have run yet
            end
            if pendingPlay and bar.xp and bar.maxXP then
                keepBaseline = true;
                StopAnimation();
                SetBarWidthByPercentage(bar.xp / bar.maxXP);
            else
                Snap();
            end
            pendingPlay = false;
            frame:SetAlpha(0);
            frame:Show();
            UpdateNotches();
        end
        if fadeTarget ~= 1 then
            fadeTarget = 1;
            -- Fades in as fast as the parchment opens, or as "Show on Hover" does.
            local duration = addon.GetDBValue("OpenAnimationDuration") or 0.25;
            if hoverMode and not (parchmentShown or lingerLeft > 0) then
                duration = HOVER_FADE;
            end
            fadeSpeed = (duration > 0) and (1 / duration) or 1000;
            controller:SetScript("OnUpdate", Fade_OnUpdate);
        end
    elseif frame:IsShown() and fadeTarget == 1 then
        fadeTarget = 0;
        fadeSpeed = 1 / (hoverMode and HOVER_FADE or FADE_OUT_DURATION);
        controller:SetScript("OnUpdate", Fade_OnUpdate);
    end
    NotifyPlacement();
end

function ExperienceBar:IsShown()
    return frame:IsShown()
end

-- Whether the bar has its place at the screen edge: shown, or hidden by "Show on Hover". The reputation bar then
-- sits on top of it either way. "ExperienceBar.PlacementChanged" fires when this changes.
local placed = false;
NotifyPlacement = function()
    local now = frame:IsShown() or HoverZoneActive() or false;
    if now ~= placed then
        placed = now;
        CallbackRegistry:Trigger("ExperienceBar.PlacementChanged");
    end
end

function ExperienceBar:IsPlaced()
    return placed
end

-- The frame that holds the bar's place, for anchoring.
function ExperienceBar:GetFrame()
    return anchorFrame
end

-- The part of the bar, as ratios from 0 to 1, that the "+N XP" block covers or is about to cover, or nil when there is
-- none. The reputation bar's block sits above it and starts only where the two would not overlap.
function ExperienceBar:GetGainRange()
    if not frame:IsShown() then
        return nil
    end
    if valueBlock:IsShown() then
        return bar.gainLeft, bar.gainRight
    end
    local currentXP, maxXP = GetXPValues();
    local oldXP, oldMax = bar.xp, bar.maxXP;
    if not (currentXP and maxXP and maxXP > 0 and oldXP and oldMax) or (currentXP == oldXP and maxXP == oldMax) then
        return nil
    end
    local levelUp = maxXP ~= oldMax or currentXP < oldXP;
    local gain = levelUp and (oldMax - oldXP + currentXP) or (currentXP - oldXP);
    if gain > 0 and bar.width * gain / oldMax > BLOCK_MIN_WIDTH then
        return oldXP / oldMax, min(1, (oldXP + gain) / oldMax)
    end
    return nil
end

-- Playing, or about to play, an animation. The reputation bar's lingering waits for this.
function ExperienceBar:IsBusy()
    if not frame:IsShown() then
        return false
    end
    if bar.animating or valueBlock:IsShown() then
        return true
    end
    local currentXP, maxXP = GetXPValues();
    return currentXP ~= nil and maxXP ~= nil and maxXP > 0 and (currentXP ~= bar.xp or maxXP ~= bar.maxXP)
end

-- The fill follows the experience by itself (Sync). The events are for showing and hiding: the level cap, and a bar
-- that could not show because the experience was not known yet.
controller:RegisterEvent("PLAYER_ENTERING_WORLD");
controller:RegisterEvent("PLAYER_XP_UPDATE");
controller:RegisterEvent("PLAYER_LEVEL_UP");
controller:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LEVEL_UP" then
        capCheckLeft = CAP_CHECK_TIME;
    end
    -- A hidden bar under "Show on Hover" keeps the experience it last showed, so a gain can be played when it comes up.
    if not frame:IsShown() and not parchmentShown and lingerLeft <= 0 and HoverZoneActive() then
        local currentXP, maxXP = UnitXP("player"), UnitXPMax("player");
        if currentXP and maxXP and maxXP > 0 then
            if bar.xp and (currentXP ~= bar.xp or maxXP ~= bar.maxXP) then
                pendingPlay = true;
                StartLinger();
            elseif not bar.xp then
                bar.xp, bar.maxXP = currentXP, maxXP;
            end
        end
    end
    ExperienceBar:Refresh();
end);

-- The cursor over the bar's place brings the bar up. Polled, and only while "Show on Hover" is on: a hidden frame
-- gets no mouse events, and the bar takes them from a frame under it.
local function Hover_OnUpdate()
    local over = anchorFrame:IsMouseOver() and not IsCapped() or false;
    if over ~= hovered then
        hovered = over;
        ExperienceBar:Refresh();
    end
end

local function LoadSettings()
    showBar = addon.GetDBBool("ShowEXPBar");
    showAlways = addon.GetDBBool("ShowEXPBarAlways");
    hoverMode = showAlways and addon.GetDBBool("ShowEXPBarHover");
    if ready and showBar and hoverMode then
        anchorFrame:SetScript("OnUpdate", Hover_OnUpdate);
    else
        anchorFrame:SetScript("OnUpdate", nil);
        hovered = false;
    end
end

CheckCap = function()
    if fadeTarget == 1 and not testValues and IsCapped() then
        capCheckLeft = 0;
        ExperienceBar:Refresh();
    end
end

CallbackRegistry:Register("PLAYER_ENTERING_WORLD", function()
    ready = true;
    LoadSettings();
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
        StartLinger();
    end
    ExperienceBar:Refresh();
end);

local function OnSettingChanged()
    LoadSettings();
    ExperienceBar:Refresh();
end

CallbackRegistry:Register("SettingChanged.ShowEXPBar", OnSettingChanged);
CallbackRegistry:Register("SettingChanged.ShowEXPBarAlways", OnSettingChanged);
CallbackRegistry:Register("SettingChanged.ShowEXPBarHover", OnSettingChanged);

-- /duibartest (StatusBarTest.lua): shows the bar with made-up experience, a level, the experience and its maximum.
-- Changing them plays the gain as a real one would. No level ends the test: the bar jumps back to the real experience.
function ExperienceBar:SetTestValues(level, xp, maxXP)
    if level then
        testValues = testValues or {};
        testValues.level, testValues.xp, testValues.maxXP = level, xp, maxXP;
    elseif testValues then
        testValues = nil;
        if frame:IsShown() then
            Snap();
        end
    end
    self:Refresh();
end
