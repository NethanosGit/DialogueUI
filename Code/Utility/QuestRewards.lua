local _, addon = ...;

-- Tells when the items of a quest that was just turned in are in the bags. The chat message can't be used for it: some
-- servers (AzerothCore) send quest rewards without one. So the rewards are noted before the turn-in, and the bags are
-- watched for them for a few seconds.
-- Triggers "QuestRewardReceived" (link, count) once for each item.
local CallbackRegistry = addon.CallbackRegistry;

local GetNumQuestRewards = GetNumQuestRewards;
local GetQuestItemInfo = GetQuestItemInfo;
local GetQuestItemLink = GetQuestItemLink;
local GetItemCount = GetItemCount;
local tonumber = tonumber;
local next = next;
local pairs = pairs;
local match = string.match;

local WATCH_TIME = 5;

local QuestRewards = CreateFrame("Frame");
addon.QuestRewards = QuestRewards;

local pending;          -- item id -> {link, count, before (how many the player had)}

local function AddReward(list, itemType, index)
    local link = GetQuestItemLink(itemType, index);
    local id = link and tonumber(match(link, "item:(%d+)"));
    if not id then return end;
    local _, _, count = GetQuestItemInfo(itemType, index);
    count = (count and count > 0) and count or 1;
    if list[id] then
        list[id].count = list[id].count + count;
    else
        list[id] = {link = link, count = count, before = GetItemCount(id) or 0};
    end
end

function QuestRewards:Stop()
    pending = nil;
    self:UnregisterEvent("BAG_UPDATE");
    self:SetScript("OnUpdate", nil);
end

local function OnUpdate(self, elapsed)
    self.t = self.t + elapsed;
    if self.t >= WATCH_TIME then
        self:Stop();
    end
end

-- FooterButtons.lua, just before the turn-in. choice: the chosen reward, 0 without a choice.
function QuestRewards:Watch(choice)
    local list = {};
    if choice > 0 then
        AddReward(list, "choice", choice);
    end
    for i = 1, GetNumQuestRewards() or 0 do
        AddReward(list, "reward", i);
    end
    if not next(list) then
        self:Stop();
        return
    end
    pending = list;
    self.t = 0;
    self:RegisterEvent("BAG_UPDATE");
    self:SetScript("OnUpdate", OnUpdate);
end

QuestRewards:SetScript("OnEvent", function(self)
    if not pending then return end;
    local received = {};
    for id, reward in pairs(pending) do
        if (GetItemCount(id) or 0) > reward.before then
            received[id] = reward;
        end
    end
    for id in pairs(received) do
        pending[id] = nil;
    end
    if not next(pending) then
        self:Stop();
    end
    for _, reward in pairs(received) do
        CallbackRegistry:Trigger("QuestRewardReceived", reward.link, reward.count);
    end
end);
