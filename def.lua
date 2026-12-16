-- The "Poster" buildable definition.
--
-- The game's paks can't get a new asset, so the definition is made at runtime:
-- a copy of the wall sign definition (same model, wall mounting, validator),
-- with its own name, description and price, added to the build catalog.
--
-- It is created inside the wall sign's package, so its path is the same on every
-- machine that runs this mod: /Game/DCT/Data/DA_Build_WallSign.DA_Build_Poster.
-- Saves store a buildable's definition by that path, and co-op sends it by path
-- too, so every player needs the mod (see README).
--
-- It must exist before the build page fills its card grid (the page does that
-- once, measured 13.12.2026) and before a save with posters loads.

local M = {}

M.TEMPLATE = "/Game/DCT/Data/DA_Build_WallSign.DA_Build_WallSign"
M.NAME = "DA_Build_Poster"
M.PATH = "/Game/DCT/Data/DA_Build_WallSign.DA_Build_Poster"
M.CATALOG = "/Game/DCT/Data/DA_DCT_BuildCatalog.DA_DCT_BuildCatalog"

-- RF_Public | RF_Standalone | RF_MarkAsRootSet (never garbage collected)
-- | RF_WasLoaded | RF_LoadCompleted (treated like a loaded asset, so its name is
-- stable for networking).
local FLAGS = 0x1 | 0x2 | 0x80 | 0x80000 | 0x200000

local function valid(o)
  if o == nil then return false end
  local ok, r = pcall(function() return o:IsValid() end)
  return ok and r == true
end

local function find(path)
  local ok, o = pcall(StaticFindObject, path)
  if ok and valid(o) then return o end
  return nil
end

function M.get() return find(M.PATH) end

-- Finds an asset, or loads it when allowed. The build page copies the catalog
-- in the same instant the game loads it (measured 13.12.2026: 27 ms too late
-- when we waited for the game), so after the first map load the mod loads the
-- wall sign definition and the catalog itself, well before any save is opened.
local function find_or_load(path, allow_load)
  local o = find(path)
  if o or not allow_load or type(LoadAsset) ~= "function" then return o end
  local ok, res = pcall(LoadAsset, path)
  if ok and valid(res) then return res end
  return find(path)
end

-- Texts and price; called on creation and again when the config changes.
function M.apply_texts(def, t)
  local ok, e = pcall(function()
    def.DisplayName = FText(t.name)
    def.Description = FText(t.description)
    def.Cost = t.cost
  end)
  if not ok then DCT.warn("poster texts not set: %s", tostring(e)) end
end

-- Creates the definition (once) and puts it into the catalog (once).
-- Returns the definition, or nil and a reason while the game isn't ready yet.
function M.ensure(texts, allow_load)
  local def = M.get()
  if not def then
    -- Only loaded by the mod when the caller says it is safe (not in the main
    -- menu, not in a creation hook); else it appears when a save starts loading.
    local tpl = find_or_load(M.TEMPLATE, allow_load)
    if not tpl then return nil, "wall sign definition not loaded yet" end
    local ok, res = pcall(StaticConstructObject, tpl:GetClass(), tpl:GetOuter(), FName(M.NAME), FLAGS, 0, false, false, tpl)
    def = M.get()
    if not def then return nil, "could not create definition: " .. tostring(ok and res or res) end
    M.apply_texts(def, texts)
    DCT.log("poster definition created: %s", def:GetFullName())
  end

  local cat = find_or_load(M.CATALOG, allow_load)
  if not cat then return def, "catalog not loaded yet" end
  local n, present = 0, false
  local ok, e = pcall(function()
    cat.Entries:ForEach(function(i, x)
      n = n + 1
      local e = x:get()
      if valid(e) and e:GetFullName() == def:GetFullName() then present = true end
    end)
  end)
  if not ok then return def, "catalog not readable: " .. tostring(e) end
  if not present then
    local ok2, e2 = pcall(function() cat.Entries[n + 1] = def end)
    local m = 0
    pcall(function() cat.Entries:ForEach(function() m = m + 1 end) end)
    if m ~= n + 1 then return def, "could not add to catalog: " .. tostring(e2) end
    DCT.log("poster added to the build catalog (entry %d)", m)
  end
  return def
end

return M
