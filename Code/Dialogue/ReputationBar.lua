local _, addon = ...;

-- Reputation bar, sitting right on top of the experience bar (ExperienceBar.lua), or at the screen edge when that bar
-- is not shown. It looks and behaves like the experience bar, in green: the fill eases to its new length, a "+N Rep"
-- block fades in over the gained piece, a new standing fills the bar to the end and continues from zero.
--
-- It shows the faction the player is watching (the game's "Show as Experience Bar" choice). When reputation changes
-- while the bar is allowed to show (a conversation is open or just closed), it switches to the faction with the
-- biggest gain (the quest's main reputation reward; the others are not played), plays it, and goes back to the watched
-- faction. A quest's rewards come in over a few events, so the changes are gathered for SETTLE_TIME before one is
-- picked. The switch is only in this bar: the game's watched faction is never changed. Changes are found by comparing a snapshot of every faction with
-- the current values when the reputation events fire. GetFactionInfo only lists the factions under expanded headers,
-- so the scan expands the collapsed ones and collapses them again at once (the selection of the Reputation window is
-- restored too).
--
-- When the experience bar plays a "+N XP" block at the same time, this bar starts only if its own block would not sit
-- in the same part of the bar: the XP block rises over this bar, so overlapping ones would draw over each other.
--
-- Textures (Textures\Shared\): the experience bar's, with StatusBar-FillShort-Green 32x16 and
-- StatusBar-ValueBlock-Green 128x64 (the Purple ones with the hue shifted).
--
-- Events that change reputation, from wow-docs: UPDATE_FACTION (the standing list or the watched faction changed)
-- and CHAT_MSG_COMBAT_FACTION_CHANGE (the player gained or lost reputation).

local L = addon.L;
local FontUtil = addon.FontUtil;
local NineSlice = addon.NineSlice;
local CallbackRegistry = addon.CallbackRegistry;
local StatusBarUtil = addon.StatusBarUtil;
local inOutSine = StatusBarUtil.inOutSine;
local BreakUpLargeNumbers = StatusBarUtil.BreakUpLargeNumbers;
local GetPixelSize = StatusBarUtil.GetPixelSize;

local CreateFrame = CreateFrame;
local UIParent = UIParent;
local GetWatchedFactionInfo = GetWatchedFactionInfo;
local GetFactionInfo = GetFactionInfo;
local GetNumFactions = GetNumFactions;
local GetSelectedFaction = GetSelectedFaction;
local SetSelectedFaction = SetSelectedFaction;
local ExpandFactionHeader = ExpandFactionHeader;
local CollapseFactionHeader = CollapseFactionHeader;
local abs = math.abs;
local floor = math.floor;
local max = math.max;
local min = math.min;

local FILE_PATH = "Interface\\AddOns\\DialogueUI\\Textures\\Shared\\";
local BACKGROUND_FILE = FILE_PATH .. "StatusBar-Background.blp";
local BORDER_FILE = FILE_PATH .. "StatusBar-Border.blp";
local FILL_FILE = FILE_PATH .. "StatusBar-FillShort-Green.blp";
local NOTCH_FILE = FILE_PATH .. "StatusBar-Notch.blp";
local VALUE_BLOCK_FILE = FILE_PATH .. "StatusBar-ValueBlock-Green.blp";

local BAR_HEIGHT = 8;
local BAR_OFFSET_Y = -1;                -- same as the experience bar's: the border's lower edge is cut off by the screen edge
local NUM_COMPARTMENTS = 20;            -- 19 notches
local SLICE_MARGIN = 6;
local SLICE_CORNER = 3;
local FILL_DURATION = 2.0;
local FADE_OUT_DURATION = 0.15;
local BLOCK_OFFSET_Y = -2;
local BLOCK_MIN_WIDTH = 24;             -- a smaller gain shows no "+N Rep" block
local EXALTED = 8;


-- The watched faction, or nil when none is watched.
local function GetWatched()
    local name, standing, barMin, barMax, value = GetWatchedFactionInfo();
    if not name or not value then
        return nil
    end
    return name, standing, barMin, barMax, value
end

local function GetRatio(barMin, barMax, value)
    local span = barMax - barMin;
    if span <= 0 then
        return 1
    end
    return min(max((value - barMin) / span, 0), 1)
end

-- Global strings of the game (FrameXML), not functions, so wow-docs does not list them.
local function GetStandingLabel(standing)
    return standing and _G["FACTION_STANDING_LABEL" .. standing] or ""
end


---------------------------------------------------------------------------
-- Frames
---------------------------------------------------------------------------

local holder = StatusBarUtil.holder;     -- shared with the experience bar, hidden with UIParent (Alt+Z)

-- Where the bar is, shown or not: "Show on Hover" looks for the cursor here.
local anchorFrame = CreateFrame("Frame", nil, holder);
anchorFrame:SetHeight(BAR_HEIGHT);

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
surface:SetGradientAlpha("HORIZONTAL", 0.5, 1, 0.5, 0, 0.5, 1, 0.5, 0.5);
surface:SetBlendMode("ADD");
surface:SetPoint("RIGHT", fill, "RIGHT", 0, 0);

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

local valueBlock = CreateFrame("Frame", nil, frame);
valueBlock:SetFrameLevel(baseLevel + 3);
valueBlock:SetHeight(32);
valueBlock:Hide();
NineSlice:Create(valueBlock, VALUE_BLOCK_FILE, {128, 64}, 8, 8, "OVERLAY");
valueBlock.Text = valueBlock:CreateFontString(nil, "OVERLAY");
valueBlock.Text:SetFontObject(FontUtil:GetOutlinedFont("DUI335_RepBarValue", 12, {0.8, 0.8, 0.8}));
valueBlock.Text:SetJustifyH("CENTER");
valueBlock.Text:SetPoint("CENTER", valueBlock, "CENTER", 0, 2);

StatusBarUtil.RegisterLabelBar(frame);     -- after the experience bar: it sits on top

-- On top of the experience bar while that one has its place, otherwise at the screen edge. Run when that changes
-- ("ExperienceBar.PlacementChanged"); anchors are only set when the answer differs.
local anchoredToXP;
local function UpdateAnchor()
    local xpBar = addon.ExperienceBar;
    local onTop = xpBar and xpBar:IsPlaced() or false;
    if onTop == anchoredToXP then
        return
    end
    anchoredToXP = onTop;
    anchorFrame:ClearAllPoints();
    if onTop then
        local xpFrame = xpBar:GetFrame();
        anchorFrame:SetPoint("BOTTOMLEFT", xpFrame, "TOPLEFT", 0, 0);
        anchorFrame:SetPoint("BOTTOMRIGHT", xpFrame, "TOPRIGHT", 0, 0);
    else
        anchorFrame:SetPoint("BOTTOMLEFT", addon.UIRoot, "BOTTOMLEFT", 0, BAR_OFFSET_Y);
        anchorFrame:SetPoint("BOTTOMRIGHT", addon.UIRoot, "BOTTOMRIGHT", 0, BAR_OFFSET_Y);
    end
end
UpdateAnchor();


---------------------------------------------------------------------------
-- Bar state
---------------------------------------------------------------------------

local bar = {
    progress = 0,       -- drawn fill, 0 to 1
    width = 0,
    name = nil,         -- the faction the bar shows
    standing = nil,
    barMin = nil,
    barMax = nil,
    value = nil,        -- reputation the bar shows or is animating to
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

-- The tooltip's faction, standing and reputation on one line, for what the bar shows.
local function UpdateLabel()
    local name, standing, barMin, barMax, value = bar.name, bar.standing, bar.barMin, bar.barMax, bar.value;
    if not name then
        return
    end
    local separator = StatusBarUtil.LABEL_SEPARATOR;
    local gained, span = value - barMin, barMax - barMin;
    local percentage = (span > 0) and floor(gained / span * 100 + 0.5) or 100;
    StatusBarUtil.ShowLabel(frame, name .. separator .. GetStandingLabel(standing) .. separator
        .. L["Format Player Rep"]:format(gained, span, percentage));
end

-- toRatio is above 1 when the fill has to pass the end of the bar (new standing) and continue from zero.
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

local function ShowGain(gain, startRatio, blockWidth)
    if blockWidth > BLOCK_MIN_WIDTH then
        valueBlock:SetWidth(blockWidth);
        valueBlock:ClearAllPoints();
        valueBlock:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", startRatio * bar.width, BLOCK_OFFSET_Y);
        valueBlock.Text:SetText(L["Format Gained Rep"]:format(gain));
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

-- Each info table is {s = standing, lo = barMin, hi = barMax, v = barValue}.
local queue = {};       -- {name, old, new}: factions whose reputation changed and are still to be played
local current;          -- the entry being played, or nil while the watched faction shows
local snapshot;         -- name -> info of every faction, from the last scan
local scanPending = false;      -- a reputation event came; the scan runs on the next frame
local SETTLE_TIME = 0.3;        -- changes are gathered this long after the last one before the biggest is picked
local settleLeft = 0;

-- Jump to a faction's reputation without animation. No name clears the bar.
local function SetShown(name, standing, barMin, barMax, value)
    StopAnimation();
    bar.name, bar.standing, bar.barMin, bar.barMax, bar.value = name, standing, barMin, barMax, value;
    SetBarWidthByPercentage(name and GetRatio(barMin, barMax, value) or 0);
end

local function SetShownInfo(name, info)
    SetShown(name, info.s, info.lo, info.hi, info.v);
end

-- Jump to what should show now.
local function Snap()
    if current then
        SetShownInfo(current.name, current.new);
    else
        SetShown(GetWatched());
    end
end

-- How much reputation was gained from old to new, and whether it is a higher standing (the bar then passes its end
-- and continues from zero). A lower standing or less reputation is no gain.
local function GetGain(old, new)
    local newStanding = new.lo ~= old.lo or new.hi ~= old.hi;
    if newStanding then
        if new.lo > old.lo then
            return (old.hi - old.v) + (new.v - new.lo), true
        end
        return nil, false
    end
    return new.v - old.v, false
end

-- The part of the bar, as ratios, that the "+N Rep" block of this change would cover, or nil when it shows none.
local function GetGainRange(old, new)
    local gain = GetGain(old, new);
    local oldSpan = old.hi - old.lo;
    if not gain or gain <= 0 or oldSpan <= 0 then
        return nil
    end
    local width = bar.width > 0 and bar.width or addon.UIRoot:GetWidth();
    local length = min(gain, oldSpan) / oldSpan;
    if width * length <= BLOCK_MIN_WIDTH then
        return nil
    end
    local left = GetRatio(old.lo, old.hi, old.v);
    return left, min(1, left + length)
end

-- Starts if the experience bar's "+N XP" block would not be over this one's.
local OVERLAP_MARGIN = 0.01;
local function CanStart(entry)
    local xpBar = addon.ExperienceBar;
    local xpLeft, xpRight;
    if xpBar then
        xpLeft, xpRight = xpBar:GetGainRange();
    end
    if not xpLeft then
        return true
    end
    local left, right = GetGainRange(entry.old, entry.new);
    if not left then
        return true
    end
    return not (left <= xpRight + OVERLAP_MARGIN and xpLeft <= right + OVERLAP_MARGIN)
end

-- Animate from what the bar shows to the info, if they differ. Runs every frame while an entry plays, so the check
-- that nothing changed comes first and creates nothing.
local function PlayTowards(info)
    if info.v == bar.value and info.lo == bar.barMin and info.hi == bar.barMax then
        bar.standing = info.s;
        return
    end

    local old = {s = bar.standing, lo = bar.barMin, hi = bar.barMax, v = bar.value};
    local gain, standingUp = GetGain(old, info);
    if gain and gain > 0 then
        local left, right = GetGainRange(old, info);
        if left then
            ShowGain(gain, left, bar.width * (right - left));
        end
    end

    -- A higher standing that the running animation has not reached the end of the bar for is still to be played.
    bar.wraps = standingUp or (bar.animating and bar.wraps and not bar.crossed);
    bar.crossed = false;
    bar.standing, bar.barMin, bar.barMax, bar.value = info.s, info.lo, info.hi, info.v;
    bar.fromRatio = bar.progress;
    bar.toRatio = GetRatio(info.lo, info.hi, info.v) + (bar.wraps and 1 or 0);
    bar.t = 0;
    bar.animating = true;
    frame:SetScript("OnUpdate", AnimFill_OnUpdate);
    UpdateLabel();
end

-- Keeps only the change with the biggest gain. Without any gain, the biggest loss.
local function KeepPrimaryOnly()
    local count = #queue;
    if count <= 1 then
        return
    end
    local best, bestScore;
    for i = 1, count do
        local entry = queue[i];
        local gain = GetGain(entry.old, entry.new);
        local score = (gain and gain > 0) and gain or -abs(entry.new.v - entry.old.v);
        if not bestScore or score > bestScore then
            best, bestScore = entry, score;
        end
    end
    queue[1] = best;
    for i = count, 2, -1 do
        queue[i] = nil;
    end
end

local function IsPlayed(entry)
    return not bar.animating and not valueBlock:IsShown()
        and bar.value == entry.new.v and bar.barMin == entry.new.lo and bar.barMax == entry.new.hi
end

-- Runs while the bar shows, with the watched faction: plays the biggest change once the changes have settled, then
-- goes back to the watched faction.
local function Update(elapsed, name, standing, barMin, barMax, value)
    if current and IsPlayed(current) then
        current = nil;
    end
    if settleLeft > 0 then
        settleLeft = settleLeft - elapsed;
    end
    if not current and #queue > 0 and settleLeft <= 0 then
        KeepPrimaryOnly();
    end
    if not current and #queue > 0 and settleLeft <= 0 and CanStart(queue[1]) then
        current = table.remove(queue, 1);
        SetShownInfo(current.name, current.old);
    end

    if current then
        PlayTowards(current.new);       -- its target may have changed again
    elseif #queue == 0 and not scanPending and name
        and (name ~= bar.name or value ~= bar.value or barMin ~= bar.barMin or barMax ~= bar.barMax) then
        -- Back to the watched faction, or a change of watched faction: no animation. Its reputation changes are in
        -- the queue, so they are played before getting here; a scan still to run may add one.
        SetShown(name, standing, barMin, barMax, value);
    end
end

frame:SetScript("OnSizeChanged", function(_, width)
    bar.width = width;
    SetBarWidthByPercentage(bar.progress);
    UpdateNotches();
end);

-- Defined below.
local CheckShown;

-- The game's reputation bar and DragonUI's are hidden while ours shows.
local replacer = StatusBarUtil.CreateReplacer({
    "ReputationWatchBar",   -- the game's
    "DragonUI_RepBar",      -- DragonUI's
});

-- A child of ours, so it runs only while the bar shows.
local watcher = CreateFrame("Frame", nil, frame);
watcher:SetScript("OnUpdate", function(_, elapsed)
    replacer.Check();
    local name, standing, barMin, barMax, value = GetWatched();
    Update(elapsed, name, standing, barMin, barMax, value);
    if StatusBarUtil.IsLabelWanted(frame) and not bar.animating and not valueBlock:IsShown() then
        StatusBarUtil.HideLabel(frame);
    end
    CheckShown(name ~= nil);
end);

frame:SetScript("OnShow", function()
    Snap();         -- the reputation may have changed, or an animation been cut off, while Alt+Z had the bar hidden
    replacer.Hide();
    StatusBarUtil.UpdateLabelAnchor();
end);

frame:SetScript("OnHide", function(self)
    for i = #queue, 1, -1 do
        queue[i] = nil;
    end
    current = nil;
    StopAnimation();
    StatusBarUtil.HideTooltip(self);
    replacer.Restore();
    StatusBarUtil.UpdateLabelAnchor();
end);


---------------------------------------------------------------------------
-- Tooltip
---------------------------------------------------------------------------

-- What the bar shows, which is not the watched faction while another one plays.
frame:SetScript("OnEnter", function(self)
    local name, standing, barMin, barMax, value = bar.name, bar.standing, bar.barMin, bar.barMax, bar.value;
    if not name then
        return
    end
    local tooltip = StatusBarUtil.BeginTooltip(self);
    local gained, span = value - barMin, barMax - barMin;
    local percentage = (span > 0) and floor(gained / span * 100 + 0.5) or 100;
    tooltip:AddLine(name, 1, 1, 1);
    tooltip:AddLine(GetStandingLabel(standing), 1, 1, 1);
    tooltip:AddLine(L["Format Player Rep"]:format(gained, span, percentage), 1, 1, 1);
    local diff = barMax - value;
    if standing ~= EXALTED and diff > 0 then
        tooltip:AddLine(L["To Next Standing Label"] .. ": |cffffffff" .. BreakUpLargeNumbers(diff) .. "|r", 1, 0.82, 0);
    end
    StatusBarUtil.ShowTooltip();
end);

frame:SetScript("OnLeave", StatusBarUtil.HideTooltip);


---------------------------------------------------------------------------
-- Showing
---------------------------------------------------------------------------

local ReputationBar = {};
addon.ReputationBar = ReputationBar;

local controller = CreateFrame("Frame", nil, addon.UIRoot);     -- always shown: events and the fade run here
local parchmentShown = false;
local ready = false;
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

-- Same linger as the experience bar: the reward arrives a moment after the parchment closes, and this bar may have
-- to wait for the experience bar before it plays.
local LINGER_TIME = 3;
local lingerLeft = 0;
local lingerDriver = CreateFrame("Frame", nil, addon.UIRoot);

-- Playing, or about to play, an animation. The experience bar stays while this is true.
function ReputationBar:IsBusy()
    return frame:IsShown() and (bar.animating or valueBlock:IsShown() or current ~= nil or #queue > 0) or false
end

local function Linger_OnUpdate(self, elapsed)
    if parchmentShown then
        return
    end
    local xpBar = addon.ExperienceBar;
    if ReputationBar:IsBusy() or (xpBar and xpBar:IsBusy()) then
        lingerLeft = max(lingerLeft, 1);        -- one more second after the animation ends
    else
        lingerLeft = lingerLeft - elapsed;
    end
    if lingerLeft <= 0 then
        lingerLeft = 0;
        self:SetScript("OnUpdate", nil);
        ReputationBar:Refresh();
    end
end

local function StartLinger()
    lingerLeft = LINGER_TIME;
    lingerDriver:SetScript("OnUpdate", Linger_OnUpdate);
end

local HOVER_FADE = 0.3;     -- fade in and out of "Show on Hover"
local hovered = false;

-- "Show on Hover" (hoverMode) only has a say while the bar is idle: no conversation, no animation.
local testing = false;       -- /duibartest runs: the bar shows whatever the settings

local function ShouldShow(hasWatched)
    return ready
        and (testing or showBar)
        and (hasWatched or current ~= nil or #queue > 0)
        and (testing or parchmentShown or lingerLeft > 0 or (showAlways and (not hoverMode or hovered)))
end

function ReputationBar:Refresh()
    if ShouldShow(GetWatched() ~= nil) then
        if not frame:IsShown() then
            UpdateAnchor();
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
end

function ReputationBar:IsShown()
    return frame:IsShown()
end

-- Runs while the bar shows: it goes when no faction is watched any more, or when "Show on Hover" has nothing left to
-- play and the cursor is away.
CheckShown = function(hasWatched)
    if fadeTarget == 1 and not ShouldShow(hasWatched) then
        ReputationBar:Refresh();
    end
end

-- The cursor over the bar's place brings the bar up. Polled, and only while "Show on Hover" is on: a hidden frame
-- gets no mouse events, and the bar takes them from a frame under it.
local function Hover_OnUpdate()
    local over = anchorFrame:IsMouseOver() and true or false;
    if over ~= hovered then
        hovered = over;
        ReputationBar:Refresh();
    end
end

CallbackRegistry:Register("ExperienceBar.PlacementChanged", UpdateAnchor);


---------------------------------------------------------------------------
-- Finding the factions that changed
---------------------------------------------------------------------------

-- Reputation changes are only collected while the bar may show, so the snapshot is taken when a conversation opens.
local function CanCollect()
    return ready and showBar and (parchmentShown or lingerLeft > 0 or showAlways)
end

local function Enqueue(name, old, new)
    if current and current.name == name then
        current.new = new;          -- changed again while playing
        return
    end
    for i = 1, #queue do
        if queue[i].name == name then
            queue[i].new = new;     -- changed again while waiting: one run from the old to the newest value
            return
        end
    end
    queue[#queue + 1] = {name = name, old = old, new = new};
    settleLeft = SETTLE_TIME;
end

-- One pass over the list: every faction (and every header with a reputation of its own) goes into a new snapshot,
-- and the ones that differ from the last snapshot into the queue, in list order. A faction that did not change keeps
-- its table, so only changes create tables. Collapsed headers are expanded as they are met, so what is under them
-- follows right after; a header hidden under a collapsed one is read once its parent is expanded, with its own state.
-- Afterwards they are collapsed again, bottom up so the indices stay valid, and every header ends as it was.
-- Returns the snapshot, how many factions it has, and whether headers were toggled.
local function ScanFactions()
    local selected = GetSelectedFaction();
    local collapsed;
    local result, count = {}, 0;
    local i = 1;
    while i <= GetNumFactions() do
        local name, _, standing, barMin, barMax, value, _, _, isHeader, isCollapsed, hasRep = GetFactionInfo(i);
        if name then
            if isHeader and isCollapsed then
                collapsed = collapsed or {};
                collapsed[name] = true;
                ExpandFactionHeader(i);
            end
            if value and (not isHeader or hasRep) then
                local old = snapshot and snapshot[name];
                if old and old.v == value and old.lo == barMin and old.hi == barMax then
                    result[name] = old;
                else
                    local new = {s = standing, lo = barMin, hi = barMax, v = value};
                    result[name] = new;
                    if old then
                        Enqueue(name, old, new);
                    end
                end
                count = count + 1;
            end
        end
        i = i + 1;
    end

    if collapsed then
        for j = GetNumFactions(), 1, -1 do
            local name, _, _, _, _, _, _, _, isHeader = GetFactionInfo(j);
            if isHeader and collapsed[name] then
                CollapseFactionHeader(j);
            end
        end
        if selected and selected > 0 then
            SetSelectedFaction(selected);
        end
    end
    return result, count, collapsed ~= nil
end

-- Expanding and collapsing headers fires UPDATE_FACTION too, maybe a frame later: those events are ignored.
local scanning = false;
local ignoreFrames = 0;
local guardDriver = CreateFrame("Frame", nil, addon.UIRoot);
local function Guard_OnUpdate(self)
    ignoreFrames = ignoreFrames - 1;
    if ignoreFrames <= 0 then
        self:SetScript("OnUpdate", nil);
    end
end

local scanDriver = CreateFrame("Frame", nil, addon.UIRoot);

local function CheckChanges()
    scanPending = false;
    scanDriver:SetScript("OnUpdate", nil);
    if not CanCollect() then
        snapshot = nil;
        return
    end
    scanning = true;
    local result, count, toggled = ScanFactions();
    scanning = false;
    if toggled then
        ignoreFrames = 3;
        guardDriver:SetScript("OnUpdate", Guard_OnUpdate);
    end
    if count > 0 then
        snapshot = result;
    end     -- else the list is not available yet
end

-- One scan per frame however many events came: UPDATE_FACTION and CHAT_MSG_COMBAT_FACTION_CHANGE come together.
local function ScanDriver_OnUpdate()
    CheckChanges();
    if (current or #queue > 0) and not parchmentShown and lingerLeft <= 0 then
        StartLinger();      -- a change while idle: the bar stays until it is played
    end
    ReputationBar:Refresh();
end

-- The bar follows the factions that changed (the scan) and the watched one (Update). The events start the scan,
-- which also shows the bar: a faction that became watched, or reputation known only after the world loaded.
controller:RegisterEvent("PLAYER_ENTERING_WORLD");
controller:RegisterEvent("UPDATE_FACTION");
controller:RegisterEvent("CHAT_MSG_COMBAT_FACTION_CHANGE");
controller:SetScript("OnEvent", function(_, event)
    if scanning or (event == "UPDATE_FACTION" and ignoreFrames > 0) then
        return
    end
    if not CanCollect() then
        snapshot = nil;     -- the bar cannot show: nothing to scan for
        return
    end
    if not scanPending then
        scanPending = true;
        scanDriver:SetScript("OnUpdate", ScanDriver_OnUpdate);
    end
end);

local function LoadSettings()
    showBar = addon.GetDBBool("ShowREPBar");
    showAlways = addon.GetDBBool("ShowREPBarAlways");
    hoverMode = showAlways and addon.GetDBBool("ShowREPBarHover");
    if ready and showBar and hoverMode then
        anchorFrame:SetScript("OnUpdate", Hover_OnUpdate);
    else
        anchorFrame:SetScript("OnUpdate", nil);
        hovered = false;
    end
end

CallbackRegistry:Register("PLAYER_ENTERING_WORLD", function()
    ready = true;
    LoadSettings();
    CheckChanges();
    ReputationBar:Refresh();
end);

CallbackRegistry:Register("ParchmentShown", function()
    parchmentShown = true;
    lingerLeft = 0;
    lingerDriver:SetScript("OnUpdate", nil);
    snapshot = nil;
    CheckChanges();         -- the values to compare with
    ReputationBar:Refresh();
end);

CallbackRegistry:Register("ParchmentHidden", function()
    parchmentShown = false;
    StartLinger();          -- also when the bar is not shown: the reward may be for a faction that is not watched
    ReputationBar:Refresh();
end);

local function OnSettingChanged()
    LoadSettings();
    snapshot = nil;
    CheckChanges();
    ReputationBar:Refresh();
end

CallbackRegistry:Register("SettingChanged.ShowREPBar", OnSettingChanged);
CallbackRegistry:Register("SettingChanged.ShowREPBarAlways", OnSettingChanged);
CallbackRegistry:Register("SettingChanged.ShowREPBarHover", OnSettingChanged);

-- /duibartest (StatusBarTest.lua): plays made-up changes, {name, old, new} with info tables, as real ones are played.
function ReputationBar:StartTest(entries)
    testing = true;
    for i = 1, #entries do
        local entry = entries[i];
        Enqueue(entry.name, entry.old, entry.new);
    end
    self:Refresh();
end

function ReputationBar:EndTest()
    testing = false;
    self:Refresh();
end
