-- Finds placed Posters, shows their image, and sets a new image URL when the
-- player looks at a Poster and presses the key (default V, as in Ctrl+V).
--
-- A Poster is a wall sign that either
--   * has the Poster definition in the build manager's Placed list (just built), or
--   * carries a poster tag or URL stroke on its board (see urlstroke.lua).
-- Saving: the game restores a save's buildables before this mod can create the
-- Poster definition (it is made at runtime), so a Poster saved as "Poster" was
-- dropped on load (measured 14.12.2026). So the host gives every Poster a tag
-- stroke and then switches its Placed entry to the plain wall sign definition:
-- the save holds an ordinary wall sign, the game always restores it, and the tag
-- turns it back into a Poster. Without the mod it simply stays a wall sign.
-- The URL lives in strokes on the board too: the game replicates and saves
-- them, and every player reads them from there.
local display = require("display")
local fetch = require("fetch")
local urls = require("url")
local stroke = require("urlstroke")
local timer = require("timer")

local M = {}
local POSTER_DEF = "DA_Build_Poster"
local WALLSIGN_DEF = "/Game/DCT/Data/DA_Build_WallSign.DA_Build_WallSign"
local REACH = 450          -- cm from the camera; the game allows drawing up to 550
local BATCH_GAP = 250      -- ms between draw RPCs (the game wants >= 200)

local TEXT = {
  en = {
    failed = "Poster: image failed (%s)",
    setting = "Poster: setting image %s",
    not_url = "Poster: the clipboard has no usable image link (%s)",
    clip_failed = "Poster: cannot read the clipboard (%s)",
    busy = "Poster: still saving the previous link, try again in a moment",
    no_write = "Poster: the link could not be saved on the poster (%s)",
    resized = "Poster: %d %%, %s",
    action = "Change size (%s = shape)",
    object = "Poster",
    mode_on = "Poster size: mouse wheel = bigger/smaller, %s = shape, E or left click = done, right click = cancel",
    mode_label = "%d %% %s - E = done",
    cancelled = "Poster: size not changed",
    unchanged = "Poster: size not changed",
    shapes = { landscape = "landscape", portrait = "portrait", square = "square" },
  },
  nl = {
    failed = "Poster: afbeelding mislukt (%s)",
    setting = "Poster: afbeelding instellen %s",
    not_url = "Poster: het klembord bevat geen bruikbare afbeeldingslink (%s)",
    clip_failed = "Poster: klembord niet leesbaar (%s)",
    busy = "Poster: de vorige link wordt nog opgeslagen, probeer het zo opnieuw",
    no_write = "Poster: de link kon niet op de poster worden opgeslagen (%s)",
    resized = "Poster: %d %%, %s",
    action = "Formaat wijzigen (%s = vorm)",
    object = "Poster",
    mode_on = "Posterformaat: muiswiel = groter/kleiner, %s = vorm, E of linksklik = klaar, rechtsklik = annuleren",
    mode_label = "%d %% %s - E = klaar",
    cancelled = "Poster: formaat niet gewijzigd",
    unchanged = "Poster: formaat niet gewijzigd",
    shapes = { landscape = "liggend", portrait = "staand", square = "vierkant" },
  },
}

local cfg = {}
local lang = "en"
local posters = {}      -- key -> { actor, handle, url, img_key, size, shape, name, sig, writing }
local candidates = {}   -- key -> { actor, t }   wall signs not checked yet
local signs = {}        -- key -> { actor, sig } ordinary wall signs (a tag can still arrive)
-- New wall signs are checked on the 50 ms tick for 2 s (not only every 500 ms),
-- so a just placed Poster shows its whiteboard for at most a moment.
local fast_until = -1
local textures = {}     -- "url|aspect" or "ui:<name>" -> texture
local loading = {}      -- "url|aspect" -> true while the worker has it
local toasted = {}      -- url -> true (one failure toast per URL per session)
-- Links this player set or chose to load in this session. With load_others off,
-- only these (and images already in the cache) are downloaded.
local allowed = {}      -- url -> true
local mode = nil        -- resize mode: { p, size, shape, orig_size, orig_shape, t } (see below)

local valid = display.valid

-- Delayed calls. Not DCT.after: its UE4SS delayed action lost the function
-- reference ("Ref was not function", 14.12.2026) and a URL write stalled. This
-- queue runs on the 50 ms game-thread tick started in M.init (see timer.lua).
local queue = {}
local function later(ms, fn)
  queue[#queue + 1] = { due = os.clock() + ms / 1000, fn = fn }
end
local function run_queue()
  if #queue == 0 then return end
  local now, due, keep = os.clock(), {}, {}
  for _, j in ipairs(queue) do
    if j.due <= now then due[#due + 1] = j else keep[#keep + 1] = j end
  end
  queue = keep
  for _, j in ipairs(due) do
    local ok, e = pcall(j.fn)
    if not ok then DCT.warn("scheduled call failed: %s", tostring(e)) end
  end
end

local function L() return TEXT[lang] or TEXT.en end

local function key(o)
  local ok, a = pcall(function() return o:GetAddress() end)
  if ok and a then return a end
  return tostring(o)
end

-- Always a plain Lua string copy (a raw FName/FString value can point at
-- memory that is gone later). Checks the object first: GetFName on a null
-- object (e.g. Builder.Definition during a move session) reads address 0x18 and
-- crashes the game natively, which pcall cannot catch (crash 14.12.2026).
local function name(o)
  if not valid(o) then return "?" end
  local ok, n = pcall(function() return DCT.value(o:GetFName()) end)
  if ok and type(n) == "string" then return n end
  return "?"
end

local function toast(msg, kind)
  DCT.log("%s", msg)
  local sub = DCT.find("BaquSteamMPSubsystem")
  if not sub then return end
  local okt, ft = pcall(FText, msg)
  if okt then pcall(function() sub:PushNotification(ft, kind or 0) end) end
end

-- The controller of the player at this PC. Remembered for half a second: resize
-- mode asks every few ms, and since ModKit 0.5.1 a search also checks the world.
local my_pc, my_pc_until = nil, 0
local function local_pc()
  local now = os.clock()
  if my_pc and now < my_pc_until and valid(my_pc) then return my_pc end
  my_pc = nil
  for _, pc in ipairs(DCT.find_all("DCTPlayerController") or {}) do
    local ok, is_local = pcall(function() return pc:IsLocalController() end)
    if ok and is_local then
      my_pc, my_pc_until = pc, now + 0.5
      return pc
    end
  end
  return nil
end

-- Display ---------------------------------------------------------------------

-- Posters that show image key (URL + paper shape).
local function each_poster(img_key, f)
  for _, p in pairs(posters) do
    if p.img_key == img_key and valid(p.actor) then f(p) end
  end
end

-- Width / height of a poster's paper, as sent to the worker.
local function aspect_of(p)
  local w, h = display.dims(p.size or 1, p.shape or 1)
  return string.format("%.3f", w / h)
end

local function texture_for(file, cache_key, context)
  local tex = textures[cache_key]
  if valid(tex) then return tex end
  local t0 = os.clock()
  local err
  tex, err = display.load_texture(file, context)
  if not tex then return nil, err end
  textures[cache_key] = tex
  DCT.log("texture loaded: %s (%.0f ms)", file:match("[^/\\]+$") or file, (os.clock() - t0) * 1000)
  return tex
end

local function show_placeholder(p, kind)
  local nm = kind == "empty" and ("empty_" .. lang .. "_" .. cfg.key) or (kind .. "_" .. lang)
  local file = fetch.placeholder(nm)
  if not file then display.hide(p.handle); return false end
  local tex = texture_for(file, "ui:" .. nm, p.actor)
  if tex then return display.show(p.handle, tex) end
  display.hide(p.handle)
  return false
end

-- The paper sheet (also hides the URL strokes) and the tape. Retried until the
-- worker has drawn their colours.
local function ensure_backing(p)
  if not p.back_ok then
    local file = fetch.placeholder("backing")
    local tex = file and texture_for(file, "ui:backing", p.actor)
    p.back_ok = tex ~= nil and display.set_backing(p.handle, tex)
  end
  if not p.tape_ok then
    local file = fetch.placeholder("ducttape")
    local tex = file and texture_for(file, "ui:ducttape", p.actor)
    p.tape_ok = tex ~= nil and display.set_tape(p.handle, tex)
  end
end

local function on_result(url, img_key, ok, value, status)
  loading[img_key] = nil
  local ctx
  each_poster(img_key, function(p) ctx = ctx or p.actor end)
  if status == "ask" then
    -- Not cached, and this player has not allowed downloading it (load_others
    -- off). `value` is a card that names the website, so the player can decide.
    DCT.log("image not loaded, waits for %s: %s", cfg.key, urls.short(url))
    local card = ctx and value and texture_for(value, "ui:" .. value, ctx)
    each_poster(img_key, function(p)
      p.ask = true
      if card then display.show(p.handle, card) else display.hide(p.handle) end
    end)
    return
  end
  if ok then
    if not ctx then return end   -- no poster shows this image (in this shape) any more
    local tex, err = texture_for(value, img_key, ctx)
    if tex then
      DCT.log("image ready for %s", urls.short(url))
      each_poster(img_key, function(p) p.ask = nil; display.show(p.handle, tex) end)
      return
    end
    value = err
  end
  DCT.warn("image failed for %s: %s", urls.short(url), tostring(value))
  each_poster(img_key, function(p) show_placeholder(p, "failed") end)
  if not toasted[url] and ctx then
    toasted[url] = true
    toast(string.format(L().failed, tostring(value)), 2)
  end
end

-- Shows the image for `url` (nil = no URL on the board).
local function apply_url(p, url)
  p.ask = nil
  if url == nil then
    p.url, p.img_key = nil, nil
    p.empty_ok = not p.writing and show_placeholder(p, "empty")
    return
  end
  -- The board is data from any player: check it like a fresh URL.
  local clean, why = urls.check(url, cfg.max_url_length)
  if not clean then
    p.url, p.img_key = nil, nil
    DCT.warn("poster %s: URL on the board refused (%s)", p.name, tostring(why))
    show_placeholder(p, "failed")
    return
  end
  p.url = clean
  local aspect = aspect_of(p)
  local img_key = clean .. "|" .. aspect
  p.img_key = img_key
  local tex = textures[img_key]
  if valid(tex) then display.show(p.handle, tex); return end
  -- While a new shape downloads, the old picture stays (re-fitted); a poster
  -- without one shows the loading card.
  if not p.handle.tex then show_placeholder(p, "loading") end
  if loading[img_key] then return end
  loading[img_key] = true
  -- Downloading shows the image's website this player's IP address: with
  -- load_others off only for links this player set or chose (the cache is fine).
  local download = cfg.load_others or allowed[clean] == true
  DCT.log("%s image for %s: %s (shape %s)", download and "downloading" or "cache only:", p.name, urls.short(clean), aspect)
  fetch.request(clean, aspect, download, lang, function(ok, value, status) on_result(clean, img_key, ok, value, status) end)
end

-- Reading the URL from the board -------------------------------------------------

local function num(arr)
  local ok, n = pcall(function() return arr:GetArrayNum() end)
  return ok and n or 0
end

-- Cheap fingerprint of the board's strokes: changes when any stroke is added,
-- removed or grows.
local function signature(actor)
  local parts = {}
  pcall(function()
    actor.Strokes.Items:ForEach(function(_, el)
      local st = el:get()
      parts[#parts + 1] = tostring(st.Order) .. ":" .. tostring(st.Face) .. ":" .. num(st.Points) .. ":" .. tostring(st.bEnded)
    end)
  end)
  return table.concat(parts, ",")
end

-- Reads the poster strokes on the front face: the URL strokes (list for
-- stroke.decode), whether the poster tag is there, and the newest layout
-- ({ size, shape } or nil).
local function board_strokes(actor)
  local list, tagged, layout = {}, false, nil
  local best = -math.huge
  pcall(function()
    actor.Strokes.Items:ForEach(function(_, el)
      local st = el:get()
      if st.Face ~= 0 then return end
      local pts = {}
      st.Points:ForEach(function(_, v) pts[#pts + 1] = v:get() end)
      if #pts > 0 and stroke.is_marker(pts[1]) then
        list[#list + 1] = { order = tonumber(st.Order) or 0, points = pts }
      elseif stroke.is_tag(pts) then
        tagged = true
      else
        local size_i, shape_i = stroke.read_layout(pts)
        local order = tonumber(st.Order) or 0
        -- Newest wins; with equal Order (after loading) the later one.
        if size_i and order >= best then best = order; layout = { size_i, shape_i } end
      end
    end)
  end)
  return list, tagged, layout
end

-- The newest complete poster-URL stroke on the front face, or nil.
local function board_url(actor)
  local list = board_strokes(actor)
  if #list == 0 then return nil, nil end
  return stroke.decode(list)
end

-- A wall sign whose board says it is a Poster (tag, layout or any URL stroke).
local function board_is_poster(actor)
  local list, tagged, layout = board_strokes(actor)
  return tagged or layout ~= nil or #list > 0, tagged
end

-- Size and shape: valid numbers or the default (normal, landscape).
local function clean_layout(size_pct, shape_i)
  size_pct = tonumber(size_pct) or 100
  if size_pct < display.SIZE_MIN or size_pct > display.SIZE_MAX then size_pct = 100 end
  if not display.SHAPES[shape_i] then shape_i = 1 end
  return size_pct, shape_i
end

-- Puts the paper and tape in the poster's size and shape; true if it changed.
local function set_layout(p, size_pct, shape_i)
  size_pct, shape_i = clean_layout(size_pct, shape_i)
  if p.size == size_pct and p.shape == shape_i then return false end
  p.size, p.shape = size_pct, shape_i
  local w, h, scale = display.dims(size_pct, shape_i)
  display.set_layout(p.handle, w, h, scale)
  return true
end
local function refresh(p)
  local sig = signature(p.actor)
  if sig == p.sig then return end
  p.sig = sig
  local list, _, layout = board_strokes(p.actor)
  local url, why
  if #list > 0 then url, why = stroke.decode(list) end
  if not url and why and why ~= "incomplete" then
    DCT.warn("poster %s: URL stroke unreadable (%s)", p.name, why)
  end
  local had = p.size ~= nil
  -- In resize mode this player's preview wins until it is saved.
  local moved = false
  if not (mode and mode.p == p) then
    moved = set_layout(p, layout and layout[1] or 100, layout and layout[2] or 1)
  end
  if moved and (had or layout) then
    DCT.log("poster %s: size %d %%, %s", p.name, p.size, display.SHAPES[p.shape].name)
  end
  if url ~= p.url or (moved and url) then
    if url and url ~= p.url then DCT.log("poster %s: board URL %s", p.name, urls.short(url)) end
    apply_url(p, url)   -- a new shape needs the image cut again
  end
end

-- Writing the URL to the board ----------------------------------------------------

local function write_url(p, url)
  local pc = local_pc()
  local wb
  pcall(function() wb = pc.Whiteboard end)
  if not valid(wb) then
    toast(string.format(L().no_write, "no whiteboard component"), 2)
    return
  end
  local parts = stroke.encode(url)   -- one stroke per part, each <= 32 points
  -- The clear removes the tag and the layout too; they go first again.
  table.insert(parts, 1, stroke.tag())
  table.insert(parts, 2, stroke.layout(p.size or 100, p.shape or 1))
  local points = 0
  for _, pts in ipairs(parts) do points = points + #pts end
  local id = math.random(0x4000, 0x7F00)
  allowed[url] = true   -- this player's own link
  p.writing = true
  p.writing_since = os.clock()
  p.saved_ok = nil   -- check the tag again afterwards
  toast(string.format(L().setting, urls.short(url, 50)), 1)
  show_placeholder(p, "loading")
  DCT.log("poster %s: writing URL (%d characters, %d points, %d strokes)", p.name, #url, points, #parts)

  local function fail(why)
    p.writing = false
    DCT.warn("poster %s: writing URL failed: %s", p.name, tostring(why))
    toast(string.format(L().no_write, tostring(why)), 2)
    p.sig = nil   -- re-read the board and show what is really there
  end

  local ok, e = pcall(function() wb:ServerClearFace(p.actor, 0) end)
  if not ok then fail(e); return end

  local step = 0
  local function send_next()
    if not valid(p.actor) then p.writing = false; return end
    step = step + 1
    local last = step == #parts
    local okb, eb = pcall(function()
      wb:ServerAddStrokePoints(p.actor, 0, id + step, 0, 1, parts[step], true)
    end)
    if not okb then fail(eb); return end
    if not last then
      later(BATCH_GAP, send_next)
      return
    end
    -- Done sending; the board should show the URL soon (at once on the host).
    later(2000, function()
      p.writing = false
      if not valid(p.actor) then return end
      p.sig = nil
      refresh(p)
      if p.url ~= url then
        local _, why = board_url(p.actor)
        fail("the game did not keep the strokes: " .. tostring(why))
      end
    end)
  end
  later(BATCH_GAP + 50, send_next)
end
-- Saving as a wall sign (host only) -------------------------------------------------
-- See the top of this file. Step 1: the board gets the poster tag. Step 2, once
-- the tag is really on the board: the Placed entry switches to the wall sign
-- definition (only the host's list is saved). Measured 14.12.2026: the entry's
-- Definition can be set from Lua, and the board actor itself keeps no definition.

local wallsign_def
local function wall_sign_definition()
  if valid(wallsign_def) then return wallsign_def end
  local ok, d = pcall(StaticFindObject, WALLSIGN_DEF)
  wallsign_def = ok and valid(d) and d or nil
  return wallsign_def
end

-- The Placed entry of an actor (index and entry), or nil.
local function placed_entry(actor)
  local sub = DCT.find("BaquBuildSubsystem")
  local mgr = sub and sub:GetManager()
  if not valid(mgr) then return nil end
  local k = key(actor)
  local idx, entry
  mgr.Placed:ForEach(function(i, el)
    if idx then return end
    local e = el:get()
    local a = e.Actor
    if a and valid(a) and key(a) == k then idx, entry = i, e end
  end)
  return idx, entry, mgr
end

local function write_tag(p)
  local wb
  pcall(function() wb = local_pc().Whiteboard end)
  if not valid(wb) then return false, "no whiteboard component" end
  local ok, e = pcall(function()
    wb:ServerAddStrokePoints(p.actor, 0, math.random(0x4000, 0x7F00), 0, 1, stroke.tag(), true)
  end)
  return ok, e
end

-- The game only accepts strokes from a player near the board (MaxDrawDistance
-- 550 cm; measured 14.12.2026: a write from 23 m was dropped without an error).
local TAG_REACH = 500
local function near(actor)
  local ok, d = pcall(function()
    local a = local_pc().Pawn:K2_GetActorLocation()
    local b = actor:K2_GetActorLocation()
    return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2)
  end)
  return ok and d <= TAG_REACH
end

local function keep_in_saves(p)
  if p.saved_ok or p.writing then return end
  local _, tagged = board_is_poster(p.actor)
  if not tagged then
    -- Any player near the poster adds the tag (on a guest it goes through the
    -- game's own draw RPC to the host); nobody near: try again later.
    local now = os.clock()
    if now - (p.tag_try or -100) < 5 or not near(p.actor) then return end
    p.tag_try = now
    p.tag_tries = (p.tag_tries or 0) + 1
    local ok, e = write_tag(p)
    if not ok then DCT.warn("poster %s: poster tag not written: %s", p.name, tostring(e))
    elseif p.tag_tries <= 3 then DCT.log("poster %s: poster tag sent (try %d)", p.name, p.tag_tries) end
    return
  end
  -- Only the host's Placed list goes into the save.
  local okh, host = pcall(DCT.has_authority)
  if not (okh and host) then p.saved_ok = true; return end
  local idx, entry, mgr = placed_entry(p.actor)
  if not idx then return end   -- not registered (yet)
  if name(entry.Definition) == POSTER_DEF then
    local ws = wall_sign_definition()
    if not ws then DCT.warn("poster %s: wall sign definition not found", p.name); return end
    local ok, e = pcall(function() mgr.Placed[idx].Definition = ws end)
    if not ok then DCT.warn("poster %s: could not switch to the wall sign definition: %s", p.name, tostring(e)); return end
    local now_def = "?"
    pcall(function() now_def = name(mgr.Placed[idx].Definition) end)
    if now_def ~= "DA_Build_WallSign" then
      DCT.warn("poster %s: definition switch did not stick (%s)", p.name, now_def)
      return
    end
    DCT.log("poster %s: saved as a tagged wall sign from now on", p.name)
  end
  p.saved_ok = true
end

-- Which poster the local player is looking at (ray against the board faces;
-- no physics trace needed).
local function vec(v) return { X = v.X, Y = v.Y, Z = v.Z } end
local function dot(a, b) return a.X * b.X + a.Y * b.Y + a.Z * b.Z end

local function looked_at(pc)
  local cam = pc.PlayerCameraManager
  local o = vec(cam:GetCameraLocation())
  local r = cam:GetCameraRotation()
  local pitch, yaw = math.rad(r.Pitch), math.rad(r.Yaw)
  local dir = { X = math.cos(pitch) * math.cos(yaw), Y = math.cos(pitch) * math.sin(yaw), Z = math.sin(pitch) }
  local best, best_t
  for _, p in pairs(posters) do
    if valid(p.actor) and valid(p.handle.comp) then
      local c = p.handle.comp
      local center, n = vec(c:K2_GetComponentLocation()), vec(c:GetUpVector())
      local den = dot(dir, n)
      if den < -0.1 then   -- looking at the front
        local t = dot({ X = center.X - o.X, Y = center.Y - o.Y, Z = center.Z - o.Z }, n) / den
        if t > 0 and t <= REACH and (best_t == nil or t < best_t) then
          local h = { X = o.X + dir.X * t - center.X, Y = o.Y + dir.Y * t - center.Y, Z = o.Z + dir.Z * t - center.Z }
          local u = math.abs(dot(h, vec(c:GetForwardVector())))
          local v = math.abs(dot(h, vec(c:GetRightVector())))
          if u <= p.handle.face_w / 2 + 4 and v <= p.handle.face_h / 2 + 4 then best, best_t = p, t end
        end
      end
    end
  end
  return best, best_t
end

local last_press = -1

local function on_key()
  -- One press can arrive twice (seen 150 ms apart); treat that as one.
  local now = os.clock()
  if now - last_press < 0.4 then return end
  last_press = now
  local pc = local_pc()
  if not pc then return end
  local cursor = false
  pcall(function() cursor = pc.bShowMouseCursor end)
  if cursor then return end   -- a menu or the chat is open
  local okl, p, dist = pcall(looked_at, pc)
  if not okl then DCT.warn("poster key: %s", tostring(p)); return end
  if not p then return end    -- not looking at a poster: the key does nothing
  if p.writing then toast(L().busy, 2); return end
  -- A waiting image (load_others off, see on_result): the key loads it.
  -- Pressing the key again later pastes a link as usual.
  if p.ask and p.url then
    allowed[p.url] = true
    DCT.log("key %s on poster %s: loading the waiting image", cfg.key, p.name)
    show_placeholder(p, "loading")
    apply_url(p, p.url)
    return
  end
  DCT.log("key %s on poster %s (%.0f cm): reading the clipboard", cfg.key, p.name, dist)
  fetch.clipboard(function(ok, text)
    if not valid(p.actor) then return end
    if not ok then toast(string.format(L().clip_failed, tostring(text)), 2); return end
    local clean, why = urls.check(text, cfg.max_url_length)
    if not clean then
      -- Never log the clipboard text itself: it could be anything.
      DCT.log("clipboard refused: %s (%d characters)", tostring(why), #text)
      toast(string.format(L().not_url, tostring(why)), 2)
      return
    end
    if clean == p.url then
      DCT.log("poster %s already shows this URL", p.name)
      return
    end
    write_url(p, clean)
  end)
end

-- Finding posters ---------------------------------------------------------------

local function add(actor)
  local k = key(actor)
  if posters[k] then return end
  local handle, err = display.attach(actor)
  if not handle then
    DCT.warn("poster %s: cannot show an image (%s)", name(actor), tostring(err))
    return
  end
  local p = { actor = actor, handle = handle, name = name(actor) }
  posters[k] = p
  DCT.log("poster found: %s", p.name)
  ensure_backing(p)
  refresh(p)
end

local function placed_definitions(wanted)
  local found = {}
  local sub = DCT.find("BaquBuildSubsystem")
  local mgr = sub and sub:GetManager()
  if not valid(mgr) then return found end
  mgr.Placed:ForEach(function(_, el)
    local p = el:get()
    local a = p.Actor
    if a and valid(a) then
      local k = key(a)
      if wanted[k] then found[k] = name(p.Definition) end
    end
  end)
  return found
end

-- A wall sign that is not a Poster (yet): watched for a poster tag, because the
-- board's strokes can arrive after the actor (loading, replication to guests).
local function as_sign(k, actor)
  signs[k] = { actor = actor }
end

local function check_candidates()
  if not next(candidates) then return end
  if os.clock() > fast_until then fast_until = -1 end
  local found = placed_definitions(candidates)
  local now = os.time()
  for k, c in pairs(candidates) do
    if not valid(c.actor) then
      candidates[k] = nil
    elseif found[k] == POSTER_DEF or board_is_poster(c.actor) then
      candidates[k] = nil
      add(c.actor)
    elseif found[k] then
      candidates[k] = nil
      as_sign(k, c.actor)
    elseif now - c.t > 20 then
      -- Never registered here (preview actor, or a guest without the entry):
      -- still a Poster if a tag arrives.
      candidates[k] = nil
      as_sign(k, c.actor)
    end
  end
end

local function check_signs()
  for k, s in pairs(signs) do
    if not valid(s.actor) or posters[k] then
      signs[k] = nil
    else
      local sig = signature(s.actor)
      if sig ~= s.sig then
        s.sig = sig
        if board_is_poster(s.actor) then
          signs[k] = nil
          DCT.log("wall sign %s carries a poster tag", name(s.actor))
          add(s.actor)
        end
      end
    end
  end
end

local function watch(actor)
  local k = key(actor)
  if posters[k] or candidates[k] or signs[k] then return end
  candidates[k] = { actor = actor, t = os.time() }
  fast_until = os.clock() + 2
end

local function upkeep()
  for k, p in pairs(posters) do
    if not valid(p.actor) then
      posters[k] = nil
      DCT.log("poster removed: %s", p.name)
    elseif p.writing and os.clock() - (p.writing_since or 0) > 20 then
      p.writing = false
      p.sig = nil
      DCT.warn("poster %s: URL write did not finish, showing what is on the board", p.name)
    elseif not p.writing then
      local ok, e = pcall(refresh, p)
      if not ok then DCT.warn("poster %s: %s", p.name, tostring(e)) end
      -- No URL yet: show the "copy a link and press V" card (retried until
      -- the worker has drawn it).
      if p.url == nil and not p.empty_ok then p.empty_ok = show_placeholder(p, "empty") end
      if not (p.back_ok and p.tape_ok) then ensure_backing(p) end
      display.hide_board(p.handle)   -- in case the game showed the whiteboard again
      ok, e = pcall(keep_in_saves, p)
      if not ok then DCT.warn("poster %s: save step: %s", p.name, tostring(e)) end
    end
  end
  local ok, e = pcall(check_signs)
  if not ok then DCT.warn("wall sign check: %s", tostring(e)) end
end

-- No drawing on Posters: E still starts the game's whiteboard drawing (the
-- interaction and the sell/move aim share one collision channel, so it can't be
-- switched off there). When drawing starts on a Poster, the mod presses the
-- drawing screen's own Done button right away, and uses that E (a hold) to
-- start resize mode (design choice, 14.12.2026).

-- The drawing screens that are open now.
local function open_drawings()
  local list = {}
  for _, w in ipairs(FindAllOf("DCTWhiteboardDrawWidget") or {}) do
    local okv, shown = pcall(function() return w:IsInViewport() end)
    if okv and shown then list[#list + 1] = w end
  end
  return list
end

-- Hidden at once (same moment the game opens it, so it is never drawn) and
-- closed on the next tick; its visibility is put back for real whiteboards.
local HIDDEN = 2   -- ESlateVisibility::Hidden
local hidden_draw = {}   -- widget address -> { widget, visibility before }
local function hide_drawing_now()
  local n = 0
  for _, w in ipairs(open_drawings()) do
    local k = key(w)
    if not hidden_draw[k] then
      local ok = pcall(function()
        local before = w:GetVisibility()
        w:SetVisibility(HIDDEN)
        hidden_draw[k] = { widget = w, before = before }
      end)
      if ok then n = n + 1 end
    end
  end
  return n
end
local function restore_drawing_visibility()
  for k, h in pairs(hidden_draw) do
    if valid(h.widget) then pcall(function() h.widget:SetVisibility(h.before) end) end
    hidden_draw[k] = nil
  end
end

local function close_drawing(tries)
  local closed = false
  for _, w in ipairs(open_drawings()) do
    local okp, payload = pcall(function() return w.DoneButton.Payload end)
    if okp and payload ~= nil then
      closed = pcall(function() w:HandleToolClicked(payload) end) or closed
    end
  end
  if closed then
    restore_drawing_visibility()
    DCT.log("drawing on a poster closed")
  elseif tries > 0 then
    later(50, function() close_drawing(tries - 1) end)
  else
    restore_drawing_visibility()
    DCT.warn("could not close drawing on a poster")
  end
end

-- Resize mode ----------------------------------------------------------------------
--   mouse wheel (or arrow up/down)  size -/+ 10 %   (40 .. 250 %)
--   E (tap)                         next shape: landscape, portrait, square
--   left click                      done: saved as a layout stroke on the board
--   right click                     cancel
-- Walking away or 20 s without input also ends it (saved). Only the player in
-- resize mode sees the preview; the others see the result once it is saved.
-- The mouse wheel has no UE4SS key bind, so while the mode is on, a timer
-- reads it from the player controller every frame.
local WHEEL_UP = { KeyName = FName("MouseScrollUp") }
local WHEEL_DOWN = { KeyName = FName("MouseScrollDown") }
local MODE_IDLE = 20     -- s
local MODE_REACH = 600   -- cm from the poster

local function shape_name(i)
  local n = display.SHAPES[i].name
  return L().shapes[n] or n
end

local function write_layout(p, size_pct, shape_i)
  local wb
  pcall(function() wb = local_pc().Whiteboard end)
  if not valid(wb) then return false, "no whiteboard component" end
  return pcall(function()
    wb:ServerAddStrokePoints(p.actor, 0, math.random(0x4000, 0x7F00), 0, 1, stroke.layout(size_pct, shape_i), true)
  end)
end

local function end_mode(save, why)
  local m = mode
  if not m then return end
  mode = nil
  local p = m.p
  if not valid(p.actor) then return end
  DCT.log("poster %s: resize mode ends (%s)", p.name, tostring(why))
  if not save then
    set_layout(p, m.orig_size, m.orig_shape)
    DCT.log("poster %s: resize cancelled", p.name)
    toast(L().cancelled, 0)
    return
  end
  if m.size == m.orig_size and m.shape == m.orig_shape then
    DCT.log("poster %s: resize ended without changes", p.name)
    toast(L().unchanged, 0)
    return
  end
  local ok, e = write_layout(p, m.size, m.shape)
  if not ok then
    DCT.warn("poster %s: size not saved: %s", p.name, tostring(e))
    set_layout(p, m.orig_size, m.orig_shape)
    return
  end
  -- A new shape needs the image cut again (a new size does not).
  if p.url and m.shape ~= m.orig_shape then apply_url(p, p.url) end
  DCT.log("poster %s: resized to %d %%, %s", p.name, m.size, display.SHAPES[m.shape].name)
  toast(string.format(L().resized, m.size, shape_name(m.shape)), 1)
end

local function mode_step(delta, next_shape, source)
  local m = mode
  if not m then return end
  if delta ~= 0 then
    m.size = math.max(display.SIZE_MIN, math.min(display.SIZE_MAX, m.size + delta * display.SIZE_STEP))
  end
  if next_shape then m.shape = m.shape % #display.SHAPES + 1 end
  m.t = os.clock()
  set_layout(m.p, m.size, m.shape)
  -- No log line per step (one per wheel notch was too much); the end of the
  -- resize mode logs the result. `source` (wheel, arrow, key) is kept for probes.
end

-- Every frame while the mode is on. Returns true to stop.
local function mode_frame()
  local m = mode
  if not m then return true end
  if not valid(m.p.actor) then mode = nil; return true end
  local pc = local_pc()
  if not pc then return false end
  local cursor = false
  pcall(function() cursor = pc.bShowMouseCursor end)
  if not cursor then
    local up, down = false, false
    pcall(function() up = pc:WasInputKeyJustPressed(WHEEL_UP) end)
    pcall(function() down = pc:WasInputKeyJustPressed(WHEEL_DOWN) end)
    if up then mode_step(1, false, "wheel") elseif down then mode_step(-1, false, "wheel") end
  end
  local far = false
  pcall(function()
    local a, b = pc.Pawn:K2_GetActorLocation(), m.p.actor:K2_GetActorLocation()
    far = math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2) > MODE_REACH
  end)
  if far or os.clock() - m.t > MODE_IDLE then
    end_mode(true, far and "walked away" or "no input for 20 s")
    return true
  end
  return false
end

local function start_mode(p)
  if mode and mode.p == p then return end
  if mode then end_mode(true, "another poster") end
  if p.writing then toast(L().busy, 2); return end
  local size, shape = p.size or 100, p.shape or 1
  mode = { p = p, size = size, shape = shape, orig_size = size, orig_shape = shape, t = os.clock() }
  DCT.log("poster %s: resize mode", p.name)
  toast(string.format(L().mode_on, cfg.shape_key), 0)
  timer.every(5, function()
    local ok, r = pcall(mode_frame)
    if not ok then DCT.warn("resize mode: %s", tostring(r)); mode = nil; return true end
    return r
  end, "resize mode")
end

-- Key presses only count in the mode, not with a menu or the chat open.
local key_last = {}
local function mode_key(name, fn)
  return function()
    if not mode then return end
    local now = os.clock()
    if now - (key_last[name] or -1) < 0.2 then return end   -- one press can arrive twice
    key_last[name] = now
    local pc = local_pc()
    local cursor = false
    pcall(function() cursor = pc.bShowMouseCursor end)
    if cursor then return end
    fn()
  end
end

-- The shape key (default F): next shape. In resize mode part of the preview,
-- otherwise saved at once for the poster the player looks at.
local function on_shape_key()
  if mode then mode_step(0, true, cfg.shape_key); return end
  local pc = local_pc()
  if not pc then return end
  local okl, p = pcall(looked_at, pc)
  if not okl or not p then return end
  if p.writing then toast(L().busy, 2); return end
  local shape = (p.shape or 1) % #display.SHAPES + 1
  local ok, e = write_layout(p, p.size or 100, shape)
  if not ok then DCT.warn("poster %s: shape not saved: %s", p.name, tostring(e)); return end
  set_layout(p, p.size or 100, shape)
  if p.url then apply_url(p, p.url) end
  DCT.log("poster %s: shape %s", p.name, display.SHAPES[shape].name)
  toast(string.format(L().resized, p.size or 100, shape_name(shape)), 0)
end

-- E on a Poster (the game's interaction opens its drawing screen): starts
-- resize mode, or ends it (saved) when it is already on for this poster.
local function on_begin_drawing(_, board)
  local b = board:get()
  local p = posters[key(b)]
  if not p then return end   -- an ordinary wall sign: drawing is fine
  local n = 0
  pcall(function() n = hide_drawing_now() end)
  if n == 0 then later(0, function() hide_drawing_now() end) end
  later(0, function() close_drawing(8) end)
  local ok, e = pcall(function()
    if mode and mode.p == p then end_mode(true, "E") else start_mode(p) end
  end)
  if not ok then DCT.warn("poster resize: %s", tostring(e)) end
end

-- The game's "E Draw on the whiteboard" hint says "E Change size" on a Poster
-- (in resize mode: the current size and shape). While the game's interaction
-- focus is on a Poster, the prompt's texts are replaced (the game sets them
-- again for the next thing in focus).
local prompt = { widget = nil, pawn = nil }

local function prompt_widget()
  if valid(prompt.widget) then return prompt.widget end
  prompt.widget = nil
  for _, w in ipairs(FindAllOf("DCTInteractionPromptWidget") or {}) do
    local ok, shown = pcall(function() return w:IsInViewport() end)
    if ok and shown then prompt.widget = w; break end
  end
  return prompt.widget
end

local function set_text(block, text)
  if block == nil then return end
  local cur
  pcall(function() cur = DCT.value(block:GetText():ToString()) end)
  if cur ~= text then pcall(function() block:SetText(FText(text)) end) end
end

local function set_prompt_texts(p)
  local w = prompt_widget()
  if not w then return end
  local t = L()
  local action = string.format(t.action, cfg.shape_key)
  if mode and mode.p == p then action = string.format(t.mode_label, mode.size, shape_name(mode.shape)) end
  pcall(function() set_text(w.ActionText, action) end)
  pcall(function() set_text(w.ObjectText, t.object) end)
end

local function focused_actor()
  if not valid(prompt.pawn) then
    prompt.pawn = nil
    local pc = local_pc()
    pcall(function() prompt.pawn = pc.Pawn end)
  end
  local a
  pcall(function() a = prompt.pawn:GetInteractionComponent():GetFocusedActor() end)
  return a
end

local function update_prompt()
  if not next(posters) then return end
  local a = focused_actor()
  local p = a ~= nil and valid(a) and posters[key(a)] or nil
  if p then set_prompt_texts(p) end
end

-- Build preview ----------------------------------------------------------------------
-- While the local player places a Poster (or moves one), the game's green/red
-- build preview gets the poster's shape instead of the whiteboard (see
-- display.ghost_attach). Only on this player's screen; nothing is sent.
local WALLSIGN_MESH = "SM_DCT_WallSign"
local ghosts = {}          -- ghost mesh address -> handle
local ghost_pc = nil
local ghost_fail_until = -1
local ghost_touched = false   -- a wall sign ghost was hidden in this build session

local function clear_ghosts()
  for k, g in pairs(ghosts) do
    display.ghost_detach(g)
    ghosts[k] = nil
  end
end

-- Size and shape for the preview, or nil when no Poster is placed or moved.
local function ghost_layout(b)
  local active = false
  pcall(function() active = b:IsSessionActive() end)
  if not active then return nil end
  -- Moving first: during a move the Definition is also DA_Build_Poster
  -- (measured 14.12.2026), but the moved poster keeps its own size and shape.
  local moving = false
  pcall(function() moving = b:IsMoveSession() end)
  if moving then
    local held
    pcall(function() held = b:GetHeldActor() end)
    local p = held ~= nil and valid(held) and posters[key(held)] or nil
    if p then return p.size or 100, p.shape or 1 end
  end
  local def_name
  pcall(function() def_name = name(b.Definition) end)
  if def_name == POSTER_DEF then return 100, 1 end   -- a new Poster starts at normal size
  return nil
end

-- Shows the game's own wall sign ghost again wherever it is still hidden (also
-- a ghost the game made from a hidden one, or one the mod lost track of).
local function unhide_wall_ghosts(pv)
  pcall(function()
    pv.GhostMeshes:ForEach(function(_, el)
      local c = el:get()
      local mesh
      pcall(function() mesh = name(c.StaticMesh) end)
      if mesh == WALLSIGN_MESH and c.bHiddenInGame then c:SetHiddenInGame(false, false) end
    end)
  end)
end

local function ghost_texture(b, pv)
  local allowed = true
  pcall(function() allowed = b:GetPlacementState().Check.bAllowed end)
  local nm = allowed and "ghost_ok" or "ghost_bad"
  local file = fetch.placeholder(nm)
  return file and texture_for(file, "ui:" .. nm, pv) or nil
end

local function update_ghost()
  if not valid(ghost_pc) then ghost_pc = local_pc() end
  local b
  pcall(function() b = ghost_pc.Builder end)
  local size, shape
  if b ~= nil and valid(b) then size, shape = ghost_layout(b) end
  local pv
  if b ~= nil and valid(b) then pcall(function() pv = b.Preview end) end
  if not (size and valid(pv)) then
    if next(ghosts) then clear_ghosts() end
    if ghost_touched and valid(pv) then unhide_wall_ghosts(pv) end
    local still = false
    if b ~= nil and valid(b) then pcall(function() still = b:IsSessionActive() end) end
    if ghost_touched and not still then ghost_touched = false end
    return
  end
  ghost_touched = true
  local tex = ghost_texture(b, pv)
  local w, h = display.dims(size, shape)
  local seen = {}
  pv.GhostMeshes:ForEach(function(_, el)
    local c = el:get()
    if not valid(c) then return end
    local mesh
    pcall(function() mesh = name(c.StaticMesh) end)
    if mesh ~= WALLSIGN_MESH then return end
    local k = key(c)
    seen[k] = true
    local g = ghosts[k]
    if g and not display.ghost_update(g, tex, w, h) then
      display.ghost_detach(g)
      g, ghosts[k] = nil, nil
    end
    if not g and os.clock() > ghost_fail_until then
      local ng, err = display.ghost_attach(c, pv, tex, w, h)
      if ng then
        ghosts[k] = ng
        DCT.log("build preview shows a poster (%d %%, %s)", size, display.SHAPES[shape].name)
      else
        ghost_fail_until = os.clock() + 5
        DCT.warn("build preview: %s", tostring(err))
      end
    end
  end)
  for k, g in pairs(ghosts) do
    if not seen[k] then
      display.ghost_detach(g)
      ghosts[k] = nil
    end
  end
end

function M.scan()
  local n = 0
  for _, s in ipairs(DCT.find_all("DCTWallSign") or {}) do watch(s); n = n + 1 end
  return n
end

function M.count()
  local n = 0
  for _ in pairs(posters) do n = n + 1 end
  return n
end

function M.init(settings, language)
  cfg = settings
  lang = TEXT[language] and language or "en"
  display.set_fill(cfg.image_fit ~= "fit")
  DCT.on_spawn("DCTWallSign", function(a) watch(a) end)
  timer.every(500, function()
    local ok, e = pcall(check_candidates)
    if not ok then DCT.warn("poster check: %s", tostring(e)) end
    ok, e = pcall(upkeep)
    if not ok then DCT.warn("poster upkeep: %s", tostring(e)) end
  end, "posters")
  timer.every(50, function()
    local ok, e = pcall(run_queue)
    if not ok then DCT.warn("poster queue: %s", tostring(e)) end
    ok, e = pcall(update_prompt)
    if not ok then DCT.warn("poster prompt: %s", tostring(e)) end
    if fast_until > 0 and next(candidates) then
      ok, e = pcall(check_candidates)
      if not ok then DCT.warn("poster check: %s", tostring(e)) end
    end
    ok, e = pcall(update_ghost)
    if not ok then DCT.warn("poster build preview: %s", tostring(e)) end
  end, "poster tick")
  local okh, eh = pcall(DCT.hook, "/Script/AITycoon.DCTWhiteboardComponent:ClientBeginDrawing", nil, on_begin_drawing)
  if not okh then DCT.warn("cannot watch whiteboard drawing: %s", tostring(eh)) end
  local okk, e = pcall(DCT.key, cfg.key, on_key)
  if okk then
    DCT.log("poster key: %s", cfg.key)
  else
    DCT.warn("poster key %s not available (%s), using V", tostring(cfg.key), tostring(e))
    cfg.key = "V"
    pcall(DCT.key, "V", on_key)
  end
  -- Resize mode keys (they do nothing outside the mode).
  for _, b in ipairs({
    { "UP_ARROW", function() mode_step(1, false, "arrow") end },
    { "DOWN_ARROW", function() mode_step(-1, false, "arrow") end },
    { "LEFT_MOUSE_BUTTON", function() end_mode(true, "left click") end },
    { "RIGHT_MOUSE_BUTTON", function() end_mode(false, "right click") end },
  }) do
    local okb, eb = pcall(DCT.key, b[1], mode_key(b[1], b[2]))
    if not okb then DCT.warn("resize key %s not available: %s", b[1], tostring(eb)) end
  end
  -- Shape key: works with or without resize mode (same checks as the V key).
  local shape_last = -1
  local function shape_key()
    local now = os.clock()
    if now - shape_last < 0.3 then return end   -- one press can arrive twice
    shape_last = now
    local pc = local_pc()
    local cursor, building = false, false
    pcall(function() cursor = pc.bShowMouseCursor end)
    pcall(function() building = pc.Builder:IsSessionActive() end)
    if cursor or building then return end
    local ok, e = pcall(on_shape_key)
    if not ok then DCT.warn("poster shape key: %s", tostring(e)) end
  end
  local oks, es = pcall(DCT.key, cfg.shape_key, shape_key)
  if oks then
    DCT.log("poster shape key: %s", cfg.shape_key)
  else
    DCT.warn("poster shape key %s not available (%s), using F", tostring(cfg.shape_key), tostring(es))
    cfg.shape_key = "F"
    pcall(DCT.key, "F", shape_key)
  end
end

return M
