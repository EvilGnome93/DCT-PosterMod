-- The picture on the Poster's card in the build shop.
--
-- The game has no picture for our definition, so its card shows the fallback
-- symbol (a sofa). The definition can only point to a picture inside the game's
-- paks, so the mod puts its own PNG on the card after the page is made.
local display = require("display")

local M = {}
local FILE = DCT.mod.dir .. "/images/shop_icon.png"
local SIZE = 144                     -- size of the game's own shop pictures
local SHOWN, HIDDEN = 3, 2           -- HitTestInvisible, Hidden: as on the game's cards
local COLLAPSED = 1
local failed = false

local function valid(o)
  if o == nil then return false end
  local ok, r = pcall(function() return o:IsValid() end)
  return ok and r == true
end

-- The game uses a card again for another item, and then the picture of the item
-- before can still hang on it, hidden (seen 16.12.2026: a pipe rack on the Poster).
-- So the mod remembers the names of the textures it made itself.
local ours = {}

local function has_ours(card)
  local tex = card.Picture.Brush.ResourceObject
  return valid(tex) and ours[tex:GetFullName()] == true
end

-- The card shows our picture, not the sofa.
local function shown(card)
  return has_ours(card) and card.Picture:GetVisibility() == SHOWN
    and not (valid(card.FallbackGlyph) and card.FallbackGlyph:GetVisibility() ~= HIDDEN)
end

local function set(card, page)
  if not has_ours(card) then
    local tex, err = display.load_texture(FILE, page)
    if not tex then error("shop picture not loaded: " .. tostring(err), 0) end
    ours[tex:GetFullName()] = true
    card.Picture:SetBrushFromTexture(tex, false)   -- the card keeps the texture in memory
    card.Picture:SetDesiredSizeOverride({ X = SIZE, Y = SIZE })
  end
  card.Picture:SetVisibility(SHOWN)
  if valid(card.FallbackGlyph) then card.FallbackGlyph:SetVisibility(HIDDEN) end
end

-- Puts the picture on every Poster card that does not show it. The page can have
-- more than one (measured 16.12.2026: a hidden one and the one on screen), and the
-- game can make or draw a card later, so this is called often while the shop is open.
-- Returns the number of cards changed.
function M.refresh(title)
  if failed then return 0 end
  local n = 0
  for _, page in pairs(FindAllOf("DCTBuildPageWidget") or {}) do
    if valid(page) and valid(page.Grid) and page:IsVisible() then
      local grid = page.Grid
      for i = grid:GetChildrenCount() - 1, 0, -1 do
        local card = grid:GetChildAt(i)
        -- Only cards in use (a filter hides the others).
        if valid(card) and card:GetVisibility() ~= COLLAPSED and valid(card.TitleText)
          and card.TitleText:GetText():ToString() == title and valid(card.Picture) and not shown(card) then
          local ok, e = pcall(set, card, page)
          if not ok then failed = true; error(e, 0) end   -- not again at every look
          n = n + 1
        end
      end
    end
  end
  return n
end

return M
