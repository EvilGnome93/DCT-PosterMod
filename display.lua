-- How a Poster looks: a paper sheet on the wall with the image, held by four
-- strips of black tape. The wall sign's own model (the whiteboard) and its
-- drawing surfaces are hidden; the model stays as the invisible collision, so
-- aiming, selling and moving work as before (the game's paks can't get a new
-- model, so the look is built at runtime from the engine's plane shape).
--
-- Parts, all under one unscaled anchor ("pivot") on the board:
--   paper  plain sheet, covers the poster area (also hides the URL strokes)
--   image  in front of it, as large as fits with the image's aspect ratio
--          (with image_fit "fill" the worker has already cut the image to the
--          paper's shape, so it covers the whole sheet)
--   tape   four strips across the corners
-- Only local (every player makes their own); nothing here is replicated or saved.
local M = {}

local PLANE = "/Engine/BasicShapes/Plane.Plane"
local MATERIAL = "/Engine/EngineMaterials/Widget3DPassThrough_Opaque_OneSided.Widget3DPassThrough_Opaque_OneSided"
-- Translucent: the build preview sheet (texture alpha = see-through).
local MATERIAL_GHOST = "/Engine/EngineMaterials/Widget3DPassThrough_Translucent_OneSided.Widget3DPassThrough_Translucent_OneSided"
-- Masked: the texture's alpha cuts the shape out (torn tape ends).
local MATERIAL_MASKED = "/Engine/EngineMaterials/Widget3DPassThrough_Masked_OneSided.Widget3DPassThrough_Masked_OneSided"
local MESH_CLASS = "/Script/Engine.StaticMeshComponent"
local RENDER_LIB = "/Script/Engine.Default__KismetRenderingLibrary"

-- The wall sign model (SM_DCT_WallSign, measured 14.12.2026): 7 cm deep from
-- the wall (X 0..7), 96 cm wide (Y -48..48), 62 cm high (Z 0..62).
M.PAPER_W, M.PAPER_H = 90, 58         -- normal size, landscape
M.ASPECT = M.PAPER_W / M.PAPER_H

-- Size (percent of normal) and shape; set in resize mode (see posters.lua).
M.SIZE_MIN, M.SIZE_MAX, M.SIZE_STEP = 40, 250, 10
M.SHAPES = { { name = "landscape", w = 90, h = 58 }, { name = "portrait", w = 58, h = 90 },
             { name = "square", w = 72, h = 72 } }
function M.dims(size_pct, shape_i)
  local sh = M.SHAPES[shape_i] or M.SHAPES[1]
  local scale = (tonumber(size_pct) or 100) / 100
  return sh.w * scale, sh.h * scale, scale
end
local CENTER_Z = 31        -- middle of the model's height
-- cm from the board's anchor to the paper. The anchor lies 1.2 cm behind the wall's collision face; the game's own
-- wall shows further back. The Area Extension mod rebuilds the hall with its face right on the collision face, plus up
-- to 0.8 cm of light strips: at 0.6 the paper was inside that wall and could not be seen (18.12.2026). 2.5 puts it
-- 1.3 cm in front of the collision face.
local WALL_GAP = 2.5
local LIFT_IMAGE = 0.25    -- cm in front of the paper
local LIFT_TAPE = 0.5
local TAPE_W, TAPE_H = 11, 3.2   -- at normal size; a bit larger on big posters
local TAPE_IN = 1.8        -- cm from the paper's corner to the tape's middle
local MARGIN = 2.0         -- cm free around the image ("fit" only)
local fill = true
function M.set_fill(on) fill = on and true or false end

local function valid(o)
  if o == nil then return false end
  local ok, r = pcall(function() return o:IsValid() end)
  return ok and r == true
end
M.valid = valid

local cache = {}
local function asset(path)
  local o = cache[path]
  if valid(o) then return o end
  local ok, r = pcall(StaticFindObject, path)
  if ok and valid(r) then cache[path] = r; return r end
  return nil
end

local ID = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = 0, Y = 0, Z = 0 },
             Scale3D = { X = 1, Y = 1, Z = 1 } }

local function attach_to(c, parent)
  c:K2_AttachToComponent(parent, FName("None"), 0, 0, 0, false)   -- keep relative
end

-- One flat plane under the pivot, hidden until it gets a texture.
-- Pivot space: X = right, Y = down, Z = out of the wall.
local function plane(actor, pivot, x, y, z, yaw, w, h, material)
  local c = actor:AddComponentByClass(asset(MESH_CLASS), true, ID, false)
  assert(valid(c), "component not created")
  attach_to(c, pivot)
  c:SetStaticMesh(asset(PLANE))
  c:SetCollisionEnabled(0)
  c:SetCastShadow(false)
  c:SetVisibility(false, false)
  c:K2_SetRelativeLocationAndRotation({ X = x, Y = y, Z = z }, { Pitch = 0, Yaw = yaw, Roll = 0 }, false, {}, false)
  c:SetRelativeScale3D({ X = w / 100, Y = h / 100, Z = 1 })
  local mid = c:CreateDynamicMaterialInstance(0, asset(material or MATERIAL), FName("None"))
  assert(valid(mid), "material not created")
  return c, mid
end

-- The game's own parts of the board that must not be seen on a Poster.
local function own_parts(actor)
  local t = {}
  for _, n in ipairs({ "ArtMesh", "FrontSurface", "BackSurface" }) do
    local c
    pcall(function() c = actor[n] end)
    if valid(c) then t[#t + 1] = c end
  end
  return t
end

-- Hides the whiteboard look (again, if the game showed it). Collision stays.
function M.hide_board(handle)
  for _, c in ipairs(handle.hidden or {}) do
    if valid(c) then
      pcall(function() if c:IsVisible() then c:SetVisibility(false, false) end end)
    end
  end
end

-- Creates the (hidden) poster parts. Returns a handle or nil, reason.
function M.attach(actor)
  if not (asset(PLANE) and asset(MATERIAL) and asset(MATERIAL_MASKED) and asset(MESH_CLASS)) then
    return nil, "engine assets missing"
  end
  local art
  pcall(function() art = actor.ArtMesh end)
  if not valid(art) then return nil, "board mesh missing" end
  local ok, res = pcall(function()
    -- Plane X = board right (texture U), plane Y = down (texture V), normal = out of the wall.
    -- The anchor is an empty mesh component (no mesh, no collision): a plain
    -- SceneComponent could not be added this way (measured 14.12.2026).
    local pivot = actor:AddComponentByClass(asset(MESH_CLASS), true, ID, false)
    assert(valid(pivot), "anchor not created")
    attach_to(pivot, art)
    pivot:SetCollisionEnabled(0)
    pivot:K2_SetRelativeLocationAndRotation({ X = WALL_GAP, Y = 0, Z = CENTER_Z }, { Pitch = 0, Yaw = -90, Roll = 90 }, false, {}, false)
    local W, H = M.PAPER_W, M.PAPER_H
    local back, back_mid = plane(actor, pivot, 0, 0, 0, 0, W, H)
    local c, mid = plane(actor, pivot, 0, 0, LIFT_IMAGE, 0, W, H)
    local tapes = {}
    for i, s in ipairs({ { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } }) do
      -- Hand-made look: every strip a little different in angle and length.
      local tc, tmid = plane(actor, pivot, 0, 0, LIFT_TAPE + i * 0.02, 0, TAPE_W, TAPE_H, MATERIAL_MASKED)
      tapes[#tapes + 1] = { comp = tc, mid = tmid, sx = s[1], sy = s[2], z = LIFT_TAPE + i * 0.02,
                            turn = math.random(-7, 7), len = 0.9 + math.random() * 0.25 }
    end
    local handle = { pivot = pivot, comp = c, mid = mid, back = back, back_mid = back_mid, tapes = tapes,
                     actor = actor, hidden = own_parts(actor) }
    M.set_layout(handle, W, H, 1)
    M.hide_board(handle)
    return handle
  end)
  if not ok then return nil, tostring(res) end
  return res
end

-- Paper size in cm (w x h) and tape scale: moves the paper, tape and image.
function M.set_layout(handle, W, H, scale)
  if not handle then return false end
  local ok, e = pcall(function()
    handle.back:SetRelativeScale3D({ X = W / 100, Y = H / 100, Z = 1 })
    local ts = 0.8 + 0.2 * (scale or 1)
    for _, t in ipairs(handle.tapes) do
      -- Across the corner: at right angles to the line from the middle to it.
      local yaw = ((t.sx * t.sy == 1) and -40 or 40) + t.turn
      t.comp:K2_SetRelativeLocationAndRotation(
        { X = t.sx * (W / 2 - TAPE_IN * ts), Y = t.sy * (H / 2 - TAPE_IN * ts), Z = t.z },
        { Pitch = 0, Yaw = yaw, Roll = 0 }, false, {}, false)
      t.comp:SetRelativeScale3D({ X = TAPE_W * ts * t.len / 100, Y = TAPE_H * ts / 100, Z = 1 })
    end
  end)
  if not ok then DCT.warn("poster layout: %s", tostring(e)); return false end
  local m = fill and 0 or MARGIN
  handle.face_w, handle.face_h = W - 2 * m, H - 2 * m
  if handle.tex then M.show(handle, handle.tex) end   -- re-fit what is shown now
  return true
end

-- Loads a PNG as a texture (on the game thread; the worker keeps files small).
function M.load_texture(file, context)
  local lib = asset(RENDER_LIB)
  if not lib then return nil, "rendering library missing" end
  local win = file:gsub("/", "\\")
  local ok, tex = pcall(function() return lib:ImportFileAsTexture2D(context, win) end)
  if not ok or not valid(tex) then return nil, ok and "texture import failed" or tostring(tex) end
  return tex
end

local function tex_size(tex)
  local w, h = 0, 0
  pcall(function() w, h = tex:Blueprint_GetSizeX(), tex:Blueprint_GetSizeY() end)
  return w, h
end

local function set_texture(comp, mid, tex)
  if not (valid(comp) and valid(mid) and valid(tex)) then return false end
  return (pcall(function()
    mid:SetTextureParameterValue(FName("SlateUI"), tex)
    comp:SetVisibility(true, false)
  end))
end

-- The plain paper sheet.
function M.set_backing(handle, tex)
  return handle ~= nil and set_texture(handle.back, handle.back_mid, tex)
end

-- The four tape strips.
function M.set_tape(handle, tex)
  if not handle then return false end
  local all = true
  for _, t in ipairs(handle.tapes or {}) do all = set_texture(t.comp, t.mid, tex) and all end
  return all
end

-- Shows a texture on the image plane, as large as fits while keeping its aspect ratio.
function M.show(handle, tex)
  if not (handle and valid(handle.comp) and valid(handle.mid) and valid(tex)) then return false end
  local tw, th = tex_size(tex)
  if tw < 1 or th < 1 then return false end
  local fw, fh = handle.face_w, handle.face_h
  local w = math.min(fw, fh * tw / th)
  local h = w * th / tw
  local ok, e = pcall(function()
    handle.mid:SetTextureParameterValue(FName("SlateUI"), tex)
    handle.comp:SetRelativeScale3D({ X = w / 100, Y = h / 100, Z = 1 })
    handle.comp:SetVisibility(true, false)
  end)
  if not ok then DCT.warn("poster display: %s", tostring(e)) end
  if ok then handle.tex = tex end
  return ok
end

function M.hide(handle)
  if handle and valid(handle.comp) then pcall(function() handle.comp:SetVisibility(false, false) end) end
  if handle then handle.tex = nil end
end

-- Build preview ("ghost") -------------------------------------------------------
-- While a Poster is placed or moved, the game's build preview shows a ghost copy
-- of the wall sign model (a StaticMeshComponent in BaquBuildPreviewActor's
-- GhostMeshes, with the green/red ghost material). That copy is hidden with
-- SetHiddenInGame (the game itself switches its normal visibility, which the
-- sheet follows), and a see-through sheet in the poster's shape is attached to
-- it. The game's ghost material shows almost nothing on a flat sheet (measured
-- 14.12.2026), so the sheet has its own green / red texture, chosen from the
-- game's "can place here" check (see posters.lua).

-- comp: the ghost mesh component, owner: the preview actor. Returns a handle or nil, reason.
function M.ghost_attach(comp, owner, tex, W, H)
  if not (asset(PLANE) and asset(MESH_CLASS) and asset(MATERIAL_GHOST)) then return nil, "engine assets missing" end
  local ok, res = pcall(function()
    local pivot = owner:AddComponentByClass(asset(MESH_CLASS), true, ID, false)
    assert(valid(pivot), "anchor not created")
    attach_to(pivot, comp)
    pivot:SetCollisionEnabled(0)
    pivot:K2_SetRelativeLocationAndRotation({ X = WALL_GAP, Y = 0, Z = CENTER_Z }, { Pitch = 0, Yaw = -90, Roll = 90 }, false, {}, false)
    local sheet = owner:AddComponentByClass(asset(MESH_CLASS), true, ID, false)
    assert(valid(sheet), "sheet not created")
    attach_to(sheet, pivot)
    sheet:SetStaticMesh(asset(PLANE))
    sheet:SetCollisionEnabled(0)
    sheet:SetCastShadow(false)
    local mid = sheet:CreateDynamicMaterialInstance(0, asset(MATERIAL_GHOST), FName("None"))
    assert(valid(mid), "material not created")
    local t
    if valid(tex) then mid:SetTextureParameterValue(FName("SlateUI"), tex); t = tex:GetAddress() end
    sheet:SetRelativeScale3D({ X = W / 100, Y = H / 100, Z = 1 })
    comp:SetHiddenInGame(true, false)
    return { comp = comp, pivot = pivot, sheet = sheet, mid = mid, w = W, h = H, tex = t }
  end)
  if not ok then return nil, tostring(res) end
  return res
end

-- Keeps the sheet in step: the ghost's own visibility, colour and size.
function M.ghost_update(g, tex, W, H)
  if not (valid(g.comp) and valid(g.sheet)) then return false end
  pcall(function()
    if not g.comp.bHiddenInGame then g.comp:SetHiddenInGame(true, false) end
    -- The game's own on/off flag. Not IsVisible(): in UE5 that is also false
    -- while bHiddenInGame is set, which the mod itself does above (measured
    -- 14.12.2026: the sheet stayed hidden all the time).
    local vis = true
    pcall(function() vis = g.comp.bVisible ~= false end)
    if g.sheet:IsVisible() ~= vis then g.sheet:SetVisibility(vis, false) end
    if valid(tex) then
      local addr = tex:GetAddress()
      if g.tex ~= addr then g.mid:SetTextureParameterValue(FName("SlateUI"), tex); g.tex = addr end
    end
    if g.w ~= W or g.h ~= H then
      g.w, g.h = W, H
      g.sheet:SetRelativeScale3D({ X = W / 100, Y = H / 100, Z = 1 })
    end
  end)
  return true
end

-- Removes the sheet and shows the ghost's own model again.
function M.ghost_detach(g)
  if not g then return end
  for _, c in ipairs({ g.sheet, g.pivot }) do
    if valid(c) then pcall(function() c:K2_DestroyComponent(c) end) end
  end
  if valid(g.comp) then pcall(function() g.comp:SetHiddenInGame(false, false) end) end
end

-- Removes the poster parts and shows the whiteboard again.
function M.detach(handle)
  if not handle then return end
  local list = { handle.comp, handle.back }
  for _, t in ipairs(handle.tapes or {}) do list[#list + 1] = t.comp end
  list[#list + 1] = handle.pivot
  for _, c in ipairs(list) do
    if valid(c) then pcall(function() c:K2_DestroyComponent(c) end) end
  end
  for _, c in ipairs(handle.hidden or {}) do
    if valid(c) then pcall(function() c:SetVisibility(true, false) end) end
  end
end

return M
