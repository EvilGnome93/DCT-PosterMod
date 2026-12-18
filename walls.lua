-- Walls built by other mods, made known to the game, so a Poster (and the game's own wall sign) can hang on them.
--
-- The game only hangs a wall sign on a wall in the active hall's list of wall boxes (DCTLocation.Walls, of
-- BoxComponents). Mods that add rooms (The Office, Area Extension's office) or rebuild the hall (Area Extension)
-- build their walls from blocks: the game refused them with "It hangs on a wall – aim at one" (18.12.2026).
-- This finds solid, thin, upright blocks standing on the floor, puts a box of the same size on each and adds the box
-- to the list. Nothing is saved: it is done again after every load, and again when such a wall appears or goes.
local M = {}

local THIN, LONG, TALL = 30, 100, 200   -- cm: at most this thick, at least this long and this high
local FLOOR = 20                        -- cm: it stands on the floor (the ground floor)
local SAME = 5                          -- cm: a wall the list already has (the game's own)
-- cm: the box stands out this much on both faces of the wall. In the same place as the block, the game's look at
-- the wall hit the block or the box by chance, so a wall counted only now and then (18.12.2026).
local PAD = 1.5

local ID = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = 0, Y = 0, Z = 0 },
             Scale3D = { X = 1, Y = 1, Z = 1 } }

local function valid(o)
  if o == nil then return false end
  local ok, r = pcall(function() return o:IsValid() end)
  return ok and r == true
end

local ours = {}      -- wall actor's full name -> { box, actor }
local hall = nil     -- full name of the hall the boxes belong to

local function active_hall()
  for _, loc in ipairs(DCT.find_all("DCTLocation")) do
    local ok, on = pcall(function() return loc:IsActive() end)
    if ok and on then return loc end
  end
end

-- The box of a block that is a wall, as { x, y, z, ex, ey, ez } (middle and half size), or nil.
local function wall_box(a)
  local c
  pcall(function() c = a.StaticMeshComponent end)
  if not valid(c) then return nil end
  local ok, solid = pcall(function() return c:GetCollisionEnabled() ~= 0 and c:GetCollisionObjectType() == 0 end)
  if not (ok and solid) then return nil end
  local o, e = {}, {}
  if not pcall(function() a:GetActorBounds(false, o, e, false) end) or type(o.X) ~= "number" then return nil end
  local thin, long = math.min(e.X, e.Y) * 2, math.max(e.X, e.Y) * 2
  if thin > THIN or long < LONG or e.Z * 2 < TALL or o.Z - e.Z > FLOOR then return nil end
  local w = { x = o.X, y = o.Y, z = o.Z, ex = e.X, ey = e.Y, ez = e.Z }
  if e.X < e.Y then w.ex = w.ex + PAD else w.ey = w.ey + PAD end
  return w
end

-- Does the hall's list already have a box in this place (one of the game's own walls)?
local function known(loc, w, mine)
  local found = false
  loc.Walls:ForEach(function(_, el)
    local b = el:get()
    if found or not valid(b) or mine[b:GetFullName()] then return end
    local l, e = b:K2_GetComponentLocation(), b:GetScaledBoxExtent()
    found = math.abs(l.X - w.x) < SAME and math.abs(l.Y - w.y) < SAME
      and math.abs(e.X - w.ex) < SAME and math.abs(e.Y - w.ey) < SAME
  end)
  return found
end

-- Puts the list back together: the game's own boxes, then ours that still stand.
local function rebuild_list(loc)
  local keep, mine = {}, {}
  for _, o in pairs(ours) do if valid(o.box) then mine[o.box:GetFullName()] = true end end
  loc.Walls:ForEach(function(_, el)
    local b = el:get()
    if valid(b) and not mine[b:GetFullName()] then keep[#keep + 1] = b end
  end)
  for _, o in pairs(ours) do if valid(o.box) then keep[#keep + 1] = o.box end end
  loc.Walls:Empty()
  for i, b in ipairs(keep) do loc.Walls[i] = b end
end

local function drop(o)
  if valid(o.box) then
    pcall(function() o.box:SetCollisionEnabled(0) end)
    pcall(function() o.box:K2_DestroyComponent(o.box) end)
  end
end

-- Called now and then: adds new walls, takes away boxes of walls that are gone.
function M.refresh()
  local loc = active_hall()
  if not loc then return end
  local name = loc:GetFullName()
  if name ~= hall then                     -- another hall (or a new world): start over
    for _, o in pairs(ours) do drop(o) end
    ours, hall = {}, name
  end
  local changed = false
  local seen = {}
  local mine = {}
  for _, o in pairs(ours) do if valid(o.box) then mine[o.box:GetFullName()] = true end end
  for _, a in ipairs(DCT.find_all("StaticMeshActor")) do
    local key = valid(a) and a:GetFullName()
    if key then
      local w = ours[key] == nil and wall_box(a)
      if ours[key] then
        seen[key] = true
      elseif w and not known(loc, w, mine) then
        local box = loc:AddComponentByClass(StaticFindObject("/Script/Engine.BoxComponent"), false, ID, false)
        if valid(box) then
          box:K2_SetWorldLocation({ X = w.x, Y = w.y, Z = w.z }, false, {}, true)
          box:SetBoxExtent({ X = w.ex, Y = w.ey, Z = w.ez }, true)
          box:SetCollisionObjectType(0)
          box:SetCollisionResponseToAllChannels(2)
          box:SetCollisionEnabled(3)
          ours[key] = { box = box, actor = a }
          seen[key] = true
          changed = true
        end
      end
    end
  end
  for key, o in pairs(ours) do
    if not seen[key] or not valid(o.actor) then
      drop(o)
      ours[key] = nil
      changed = true
    end
  end
  if changed then
    rebuild_list(loc)
    local n = 0
    for _ in pairs(ours) do n = n + 1 end
    DCT.log("walls of other mods for posters: %d", n)
  end
end

-- Rooms of other mods can lie outside the game's build area (Area Extension's office: "Outside of the build
-- area"). Like Area Extension does for its office furniture, the Poster skips the game's area check, and this takes
-- its place: inside the hall's build area, or on a wall of another mod.
local POSTER = "DA_Build_Poster"
local NEAR = 30              -- cm from the poster's middle to the wall's box

function M.ignore_zones(def)
  if valid(def) and DCT.get(def, "Placement.bIgnoreZones") ~= true then DCT.set(def, "Placement.bIgnoreZones", true) end
end

local function in_build_area(x, y)
  for _, g in ipairs(DCT.find_all("BaquBuildGrid")) do
    local ok, inside = pcall(function()
      local p, e = g.Area:K2_GetComponentLocation(), g.Area:GetScaledBoxExtent()
      return math.abs(x - p.X) <= e.X and math.abs(y - p.Y) <= e.Y
    end)
    if ok and inside then return true end
  end
  return false
end

local function on_our_wall(x, y)
  for _, o in pairs(ours) do
    if valid(o.box) then
      local p, e = o.box:K2_GetComponentLocation(), o.box:GetScaledBoxExtent()
      if math.abs(x - p.X) <= e.X + NEAR and math.abs(y - p.Y) <= e.Y + NEAR then return true end
    end
  end
  return false
end

-- For DCT.on_can_place: the text the player sees, or nil when the poster may go there.
M.OUTSIDE = "Outside of the build area"
function M.veto(request)
  local def = request.Definition
  if not valid(def) or def:GetFName():ToString() ~= POSTER then return nil end
  local t = request.Transform.Translation
  if in_build_area(t.X, t.Y) or on_our_wall(t.X, t.Y) then return nil end
  return M.OUTSIDE
end

-- The world is gone, and the boxes with it.
function M.forget() ours, hall = {}, nil end

return M
