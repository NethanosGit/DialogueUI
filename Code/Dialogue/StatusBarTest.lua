local _, addon = ...;

-- /duibartest: a preview of the experience and reputation bars playing a quest reward, through their real code, with
-- made-up values. Nothing of the character changes. The bars show whatever the settings, the level cap and the
-- watched faction, and go back to the real values when everything has played.
--
-- The experience goes from 30% to 55% of the bar. Three factions gain reputation; only the biggest gain is played:
--   /duibartest            +3000 Honored, under the XP "+N" block, so it waits until that block has faded;
--   /duibartest standing   +1500 from Revered to Exalted, which fills the bar to its end and continues from zero.
-- Add "levelup" to play a level up instead: from 80% of the bar to 20% of the next level.

local floor = math.floor;

local START_DELAY = 0.6;        -- the bars fade in first, from the starting values
local END_QUIET_TIME = 1.5;     -- the test ends after this long with nothing playing

-- Standings and the reputation they span (3.3.5a values).
local FRIENDLY, HONORED, REVERED, EXALTED = 5, 6, 7, 8;

-- Faction names are game data: the first three factions of the Reputation window, or these when it has fewer.
local FALLBACK_FACTIONS = {"Argent Crusade", "Kirin Tor", "The Wyrmrest Accord"};

local function GetTestFactions()
    local names = {};
    for i = 1, GetNumFactions() do
        local name, _, _, _, _, _, _, _, isHeader = GetFactionInfo(i);
        if name and not isHeader then
            names[#names + 1] = name;
            if #names == 3 then
                break
            end
        end
    end
    for i = #names + 1, 3 do
        names[i] = FALLBACK_FACTIONS[i];
    end
    return names
end

local function GetRepEntries(standingUp)
    local names = GetTestFactions();
    return {
        {name = names[1],
            old = {s = FRIENDLY, lo = 3000, hi = 9000, v = 4000},
            new = {s = FRIENDLY, lo = 3000, hi = 9000, v = 4250}},
        {name = names[2],
            old = {s = HONORED, lo = 9000, hi = 21000, v = 12000},
            new = {s = HONORED, lo = 9000, hi = 21000, v = standingUp and 12500 or 15000}},
        {name = names[3],
            old = {s = REVERED, lo = 21000, hi = 42000, v = 41000},
            new = {s = EXALTED, lo = 42000, hi = 43000, v = 42500}},
    };
end

local driver = CreateFrame("Frame");
local running = false;
local elapsedTime, quietTime, started;
local targetLevel, targetXP, targetMax, standingUp;

local function EndTest()
    driver:SetScript("OnUpdate", nil);
    running = false;
    addon.ExperienceBar:SetTestValues(nil);
    addon.ReputationBar:EndTest();
end

local function Driver_OnUpdate(_, elapsed)
    elapsedTime = elapsedTime + elapsed;
    if not started then
        if elapsedTime >= START_DELAY then
            started = true;
            addon.ExperienceBar:SetTestValues(targetLevel, targetXP, targetMax);
            addon.ReputationBar:StartTest(GetRepEntries(standingUp));
        end
        return
    end
    if addon.ExperienceBar:IsBusy() or addon.ReputationBar:IsBusy() then
        quietTime = 0;
    else
        quietTime = quietTime + elapsed;
        if quietTime >= END_QUIET_TIME then
            EndTest();
        end
    end
end

local function StartTest(levelUp, standing)
    if running then
        return
    end
    running = true;
    standingUp = standing;
    elapsedTime, quietTime, started = 0, 0, false;

    local level = UnitLevel("player");
    local maxXP = UnitXPMax("player");
    if not maxXP or maxXP <= 0 then
        maxXP = 100000;     -- at the level cap there is no maximum to borrow
    end

    if levelUp then
        addon.ExperienceBar:SetTestValues(level, floor(maxXP * 0.8), maxXP);
        targetLevel, targetXP, targetMax = level + 1, floor(maxXP * 0.2), floor(maxXP * 1.1);
    else
        addon.ExperienceBar:SetTestValues(level, floor(maxXP * 0.3), maxXP);
        targetLevel, targetXP, targetMax = level, floor(maxXP * 0.55), maxXP;
    end
    driver:SetScript("OnUpdate", Driver_OnUpdate);
end

SLASH_DUIBARTEST1 = "/duibartest";
SlashCmdList["DUIBARTEST"] = function(message)
    message = message and message:lower() or "";
    StartTest(message:find("levelup", 1, true) ~= nil, message:find("standing", 1, true) ~= nil);
end
