local _, addon = ...;

-- Money text and coin icon choice for the reward rows (retail API.GenerateMoneyText / SetCoinIcon).
local MoneyUtil = {};
addon.MoneyUtil = MoneyUtil;

local floor = math.floor;
local format = string.format;

-- 1234567 -> "1,234,567". BreakUpLargeNumbers is FrameXML and not in wow-docs.
local function Thousands(n)
    local s = format("%d", n);
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse();
    return (out:gsub("^,", ""))
end
MoneyUtil.Thousands = Thousands;

-- Short text for reward rows: "12g 34s 56c". Colored only in the Dark theme (retail GenerateMoneyText).
local COIN_COLOR = { g = "|cffffbb18", s = "|cffc5d2e8", c = "|cffe3b277" };

-- Currency Text Format ("LootUI_CurrencyTextFormat", loot window only): 1 = Text ("12g"), 2 = Icons (12 and a coin icon).
-- The coins have no Dark version, so the path is fixed.
local FORMAT_ICONS = 2;
local LOOT_ICON_SCALE = 1.5;           -- loot coins: 1.5x the item name height
local COIN_PATH = "Interface\\AddOns\\DialogueUI\\Textures\\Theme_Brown\\";
local COIN_FILE = { g = "Coin-Gold.blp", s = "Coin-Silver.blp", c = "Coin-Copper.blp" };

-- offsetY: pixels up (negative: down).
local function CoinIcon(unit, size, offsetY)
    return format("|T%s%s:%d:%d:2:%d|t", COIN_PATH, COIN_FILE[unit], size, size, offsetY or 0)
end

-- iconSize: nil writes the g / s / c letters; a number writes coin icons of that height (0 = the text's height).
-- iconOffsetY: moves the icons up (negative: down).
function MoneyUtil:GetShortText(copper, iconSize, iconOffsetY)
    copper = floor(copper or 0);
    local gold = floor(copper / 10000);
    local silver = floor((copper % 10000) / 100);
    local rest = copper % 100;

    local colorized = addon.ThemeUtil:IsDarkMode();
    local function Part(amount, unit)
        if iconSize then
            if colorized then
                return COIN_COLOR[unit] .. amount .. "|r" .. CoinIcon(unit, iconSize, iconOffsetY)
            end
            return amount .. CoinIcon(unit, iconSize, iconOffsetY)
        end
        local text = amount .. unit;
        if colorized then
            return COIN_COLOR[unit] .. text .. "|r"
        end
        return text
    end

    local parts = {};
    if gold > 0 then
        parts[#parts + 1] = Part(Thousands(gold), "g");
    end
    if silver > 0 then
        parts[#parts + 1] = Part(silver, "s");
    end
    if rest > 0 or #parts == 0 then
        parts[#parts + 1] = Part(rest, "c");
    end
    return table.concat(parts, " ")
end

-- The loot window's money text, in the format of its Currency Text Format setting. iconHeight: the item name font's
-- height; the coins are LOOT_ICON_SCALE times as tall, so they follow the loot Font Size.
function MoneyUtil:GetLootText(copper, iconHeight)
    if addon.GetDBValue("LootUI_CurrencyTextFormat") == FORMAT_ICONS then
        local textHeight = iconHeight or 0;
        local size = floor(textHeight * LOOT_ICON_SCALE + 0.5);
        -- The game draws a coin taller than the text above the digits: down by half the difference centers it on them.
        return self:GetShortText(copper, size, -floor((size - textHeight) / 2 + 0.5))
    end
    return self:GetShortText(copper)
end

-- Coin icon file by size, as retail: under 1 silver copper, under 1 gold silver, else gold.
function MoneyUtil:GetCoinFile(copper)
    if copper < 100 then
        return "Coin-Copper.blp"
    elseif copper < 10000 then
        return "Coin-Silver.blp"
    end
    return "Coin-Gold.blp"
end
