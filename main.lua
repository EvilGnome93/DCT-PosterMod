-- Poster mod 1.0.1 (worker in scripts/, images of other players only after a key press, ModKit 0.6.0).
-- Adds a "Poster" buildable (a wall sign with its own build definition) and
-- shows an image from a URL on it. Downloads run in a separate hidden worker
-- (scripts/worker.ps1), never on the game thread.

local VERSION = "1.0.1"
local dir = DCT.mod.dir

-- Poster definition --------------------------------------------------------
-- Must be in the build catalog before the build page fills its grid (it does
-- that only once) and before a save with posters loads. So: check every 100 ms
-- from game start until it is done, and also right when the build page is made.
local def = require("def")
local timer = require("timer")
local fetch = require("fetch")
local TEXTS = {
  name = "Poster",
  description = "A poster for the wall. Copy an image link, look at the poster and press V to show it.",
  cost = 150,
}
local t_start = os.clock()
local def_done, def_last_reason = false, nil
local worker_started = false
-- Loading assets ourselves only after the first map load (the main menu):
-- during engine start-up it is not safe.
local may_load = false

local function ensure_def(trigger, load_now)
  local d, reason = def.ensure(TEXTS, may_load or load_now == true)
  if d and not reason then
    if not def_done then
      def_done = true
      DCT.log("poster definition ready (%s, %.1f s after mod load)", trigger, os.clock() - t_start)
    end
    return true
  end
  if reason ~= def_last_reason then
    def_last_reason = reason
    DCT.log("poster definition waiting (%s): %s", trigger, tostring(reason))
  end
  return false
end

ensure_def("mod load")
-- Measured 13.12.2026: creating the definition in the MAIN MENU (before the
-- trip into a save) froze the game while the save loaded. So it is only made
-- after a game map (not the main menu) has loaded; there the mod loads the wall
-- sign definition and the catalog itself, to beat the build page.
local function world_name(world)
  local ok, n = pcall(function()
    if world == nil or not world:IsValid() then return "?" end   -- a null object crashes natively
    return world:GetFullName()
  end)
  return ok and tostring(n) or "?"
end

DCT.on("map_loaded", function(world)
  local name = world_name(world)
  local in_menu = name:find("MainMenu", 1, true) ~= nil
  DCT.log("map loaded: %s (main menu: %s, definition ready: %s)", name, tostring(in_menu), tostring(def_done))
  if in_menu then return end
  ensure_def("game map loaded")
end)
-- The window that works (measured 13.12.2026): while a save loads, the game
-- loads the wall sign definition about 170 ms before it makes the build page.
-- This timer runs on normal game ticks in that window: once the wall sign
-- definition is there (so we are in a save, not the main menu), it may load the
-- catalog itself. Never from a creation hook (deadlock) or the main menu (froze).
timer.every(50, function()
  if worker_started then return true end
  if not def_done then ensure_def("timer", def.get() ~= nil) end
  if def_done then
    worker_started = true
    -- Still inside the save's loading screen, and the definition is done, so
    -- this is where the one-time worker start (about 5 s, a Windows console
    -- start-up) hurts least (design choice, 13.12.2026).
    fetch.start("save loading")
  end
  return def_done
end, "definition")

-- The timer alone can be too late: on 16.12.2026 the page was made 50 ms before
-- it ran, and the Poster was missing from the shop. The player enters the save's
-- map about 120 ms before the page is made, so the Poster is added right there.
-- Loading the definitions at this moment is safe (same way in Ceiling Shelf).
-- It also runs for every next save: the game drops its catalog between maps.
DCT.hook("/Script/Engine.PlayerController:ClientRestart", nil, function()
  if world_name(DCT.world()):find("MainMenu", 1, true) then return end
  ensure_def("entering the map", true)
end)

-- The build page is created inside the save's map, just before it reads the
-- catalog (measured 13.12.2026: the catalog is not loaded yet at that moment, and
-- map_loaded for the save's map only comes after "game ready"). This hook runs
-- right at its creation, so the mod loads the catalog itself and adds the poster
-- before the page copies the list.
-- Measured 13.12.2026: LoadAsset here (and in the main menu) froze the game.
-- So the mod never loads assets itself; it only uses what the game has loaded.
DCT.on_spawn("DCTBuildPageWidget", function(page)
  local ok = ensure_def("build page created")
  DCT.log("build page created, poster definition ready: %s", tostring(ok))
end)

-- Settings, clamped here and again in the worker ----------------------------
local DEFAULTS = {
  max_url_length = 512,   -- characters
  max_download_mb = 8,    -- largest file the worker downloads
  max_image_px = 4096,    -- largest width or height accepted
  max_texture_px = 1024,  -- images are scaled down to this before display
  timeout_s = 15,         -- per download attempt
  max_redirects = 3,
  cache_mb = 200,         -- downloaded images kept on disk
  language = "auto",      -- auto, en or nl
  key = "V",              -- look at a Poster and press this to use the clipboard link (V as in Ctrl+V)
  shape_key = "F",        -- look at a Poster and press this for the next shape (E = size)
  image_fit = "fill",     -- fill: cover the whole white face (edges cut off); fit: whole image, white bars
  -- Download images that other players put on posters. Each download shows the
  -- image's website this player's IP address. Off (default): a new image from
  -- someone else waits until this player presses the key on it (own links and
  -- images already in the cache still show).
  load_others = false,
}
local LIMITS = {
  max_url_length = { 32, 2048 }, max_download_mb = { 1, 32 }, max_image_px = { 256, 8192 },
  max_texture_px = { 256, 2048 }, timeout_s = { 3, 60 }, max_redirects = { 0, 5 }, cache_mb = { 10, 2000 },
}

local function load_settings()
  local ok, c = pcall(DCT.config, DEFAULTS)
  if not ok or type(c) ~= "table" then c = {} end
  local s = {}
  for k, v in pairs(DEFAULTS) do s[k] = c[k] == nil and v or c[k] end
  for k, r in pairs(LIMITS) do
    local n = tonumber(s[k]) or DEFAULTS[k]
    s[k] = math.floor(math.min(r[2], math.max(r[1], n)) + 0.5)
  end
  s.key = tostring(s.key or "V"):upper()
  if not s.key:match("^[A-Z0-9]+$") or #s.key > 12 then s.key = "V" end
  s.shape_key = tostring(s.shape_key or "F"):upper()
  if not s.shape_key:match("^[A-Z0-9]+$") or #s.shape_key > 12 then s.shape_key = "F" end
  -- E is the game's interact key (resize); the two poster keys must differ.
  if s.shape_key == "E" then s.shape_key = "F" end
  if s.key == "E" then s.key = "V" end
  if s.shape_key == s.key then s.shape_key = s.key == "F" and "G" or "F" end
  s.image_fit = tostring(s.image_fit):lower() == "fit" and "fit" or "fill"
  -- Only an explicit "on" turns it on; anything unreadable keeps the default.
  s.load_others = tostring(s.load_others):lower() == "true"
  return s
end

local function game_language(setting)
  setting = tostring(setting or "auto"):lower()
  if setting == "en" or setting == "nl" then return setting end
  local code = "en"
  pcall(function()
    local lib = StaticFindObject("/Script/Engine.Default__KismetInternationalizationLibrary")
    local c = tostring(lib:GetCurrentLanguage():ToString()):lower():match("^(%a%a)")
    if c == "nl" then code = "nl" end
  end)
  return code
end

local SETTINGS = load_settings()
-- Not a user setting: the shape of the poster paper, for the worker's "fill" crop.
SETTINGS.fill_aspect = require("display").ASPECT
local posters = require("posters")
fetch.init(dir, SETTINGS)

-- A new map: old actors are gone (upkeep drops them); look for posters again.
-- map_loaded for a save's map can come after game_ready, so both scan.
DCT.on("map_loaded", function(world)
  if posters.started then posters.scan() end
end)

DCT.on("game_ready", function()
  ensure_def("game ready")
  if not posters.started then
    posters.started = true
    posters.init(SETTINGS, game_language(SETTINGS.language))
  end
  local n = posters.scan()
  DCT.log("Poster %s ready, authority=%s, definition %s, wall signs to check: %d", VERSION,
    tostring(DCT.has_authority()), tostring(def_done), n)
end)

-- The shop picture of the Poster.
local shopicon = require("shopicon")
local icon_sets = 0
timer.every(100, function()
  if shopicon.refresh(TEXTS.name) == 0 then return end
  icon_sets = icon_sets + 1
  if icon_sets <= 5 then DCT.log("shop picture set (%d)", icon_sets) end   -- the game may redraw the card often
end, "shop picture")

DCT.log("Poster %s loaded", VERSION)
