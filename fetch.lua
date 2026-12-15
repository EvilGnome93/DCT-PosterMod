-- Talks to the download worker (scripts/worker.ps1) through files in cache\.
-- Nothing here blocks: jobs are files, results are polled on a game-thread timer.
local timer = require("timer")
local M = {}

local dir, base
local cfg = {}
local pending = {}     -- id -> { key, t, callbacks }
local by_url = {}      -- url|aspect -> id
local clips = {}       -- id -> { t, cb }
local seq = 0
local last_launch = nil
local started = false

local function path(name) return base .. "/" .. name end

local function read(p)
  local f = io.open(p, "rb")
  if not f then return nil end
  local s = f:read("a")
  f:close()
  return s
end

local function write_atomic(p, text)
  local tmp = p .. ".tmp"
  local f, err = io.open(tmp, "wb")
  if not f then return false, err end
  f:write(text)
  f:close()
  os.remove(p)
  return os.rename(tmp, p)
end

local function worker_alive()
  local t = tonumber((read(path("worker_alive.txt")) or ""):match("%d+"))
  return t ~= nil and os.time() - t <= 8
end

local function launch()
  local ps1 = (dir .. "/scripts/worker.ps1"):gsub("/", "\\")
  -- The path is the game's install folder (not user input); still refuse
  -- anything cmd.exe could treat specially inside quotes.
  if ps1:find('[%%"\r\n]') then
    DCT.warn("worker not started: unusual mod path %s", ps1)
    return
  end
  last_launch = os.time()
  local cmd = 'start "" /MIN powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "'
    .. ps1 .. '"'
  local t0 = os.clock()
  local ok, e = pcall(os.execute, cmd)
  DCT.log("download worker started: %s (game waited %.1f s)", ok and "ok" or tostring(e), os.clock() - t0)
end

-- Starts the worker now unless it already runs. Lua can only start it through
-- cmd.exe, which holds the game for a few seconds, so main.lua calls this
-- while a save is loading. The worker then stays up until the game closes.
function M.start(reason)
  if not base then return end
  if worker_alive() then
    DCT.log("download worker already running (%s)", reason)
    return
  end
  DCT.log("starting download worker (%s)", reason)
  launch()
end

-- status: "ok", "fail" or "ask" (not in the cache, and downloading was not allowed).
local function finish(id, ok, value, status)
  local job = pending[id]
  if not job then return end
  pending[id] = nil
  by_url[job.key] = nil
  for _, cb in ipairs(job.callbacks) do
    local okc, e = pcall(cb, ok, value, status or (ok and "ok" or "fail"))
    if not okc then DCT.warn("image callback failed: %s", tostring(e)) end
  end
end

local function poll_clips(now)
  for id, c in pairs(clips) do
    local res = read(path("clip_" .. id .. ".res"))
    if res then
      os.remove(path("clip_" .. id .. ".res"))
      clips[id] = nil
      local status, value = res:match("^(%a+)\r?\n(.*)$")
      local okc, e = pcall(c.cb, status == "ok", value or "bad worker answer")
      if not okc then DCT.warn("clipboard callback failed: %s", tostring(e)) end
    elseif now - c.t > 10 then
      os.remove(path("clip_" .. id .. ".req"))
      clips[id] = nil
      pcall(c.cb, false, "no answer from the download worker")
    end
  end
end

local function poll()
  local now = os.time()
  if next(clips) then poll_clips(now) end
  if not next(pending) then return end
  for id, job in pairs(pending) do
    local res = read(path("job_" .. id .. ".res"))
    if res then
      os.remove(path("job_" .. id .. ".res"))
      local status, value = res:match("^(%a+)\r?\n(.*)$")
      value = value and value:match("^%s*(.-)%s*$")
      if status == "ok" and value and value ~= "" then
        finish(id, true, value)
      elseif status == "ask" then
        finish(id, false, value, "ask")   -- value: a card that names the website
      else
        finish(id, false, value or "bad worker answer")
      end
    elseif now - job.t > job.limit then
      os.remove(path("job_" .. id .. ".url"))
      finish(id, false, "no answer from the download worker")
    end
  end
  if next(pending) and not worker_alive() and (last_launch == nil or now - last_launch >= 20) then
    launch()
  end
end

function M.init(mod_dir, settings)
  dir = mod_dir
  base = mod_dir .. "/cache"
  M.configure(settings)
  if started then return end
  started = true
  -- Heartbeat: the worker exits when this stops (game closed or mod removed).
  local function beat()
    write_atomic(path("game_alive.txt"), tostring(os.time()))
  end
  beat()
  timer.every(2000, function() pcall(beat) end, "heartbeat")
  timer.every(250, function()
    local ok, e = pcall(poll)
    if not ok then DCT.warn("download poll: %s", tostring(e)) end
  end, "download poll")
end

-- Limits for the worker (it clamps them again).
function M.configure(settings)
  cfg = settings
  local keys = { "max_url_length", "max_download_mb", "max_image_px", "max_texture_px", "timeout_s",
                 "max_redirects", "cache_mb" }
  local parts = {}
  for _, k in ipairs(keys) do parts[#parts + 1] = string.format('"%s": %s', k, tostring(tonumber(cfg[k]) or 0)) end
  local key = tostring(cfg.key or "V")
  if not key:match("^[A-Z0-9]+$") then key = "V" end
  parts[#parts + 1] = string.format('"key": "%s"', key)
  parts[#parts + 1] = string.format('"image_fit": "%s"', cfg.image_fit == "fit" and "fit" or "fill")
  parts[#parts + 1] = string.format('"fill_aspect": %.3f', tonumber(cfg.fill_aspect) or 1.55)
  local ok, e = write_atomic(path("worker.json"), "{ " .. table.concat(parts, ", ") .. " }\n")
  if not ok then DCT.warn("cannot write worker.json: %s", tostring(e)) end
end

-- Asks for the image of an already checked URL, cut to width/height = aspect
-- (with image_fit "fill"). download = false: only from the cache, never from the
-- internet. cb(true, png_path, "ok"), cb(false, reason, "fail") or
-- cb(false, card_path, "ask") (not cached and download false; the card names the
-- website, in `lang`), later, from a timer.
function M.request(url, aspect, download, lang, cb)
  aspect = string.format("%.3f", math.min(3, math.max(0.3, tonumber(aspect) or 1.55)))
  local dl = download and "yes" or "no"
  local key = url .. "|" .. aspect .. "|" .. dl
  local id = by_url[key]
  if id then
    table.insert(pending[id].callbacks, cb)
    return
  end
  seq = seq + 1
  id = string.format("%d_%d", os.time(), seq)
  -- Line 1: the URL (checked again by the worker), line 2: the paper's shape,
  -- line 3: whether the worker may download it (or only use its cache),
  -- line 4: the language of the card if it may not.
  local ok, e = write_atomic(path("job_" .. id .. ".url"),
    url .. "\naspect " .. aspect .. "\ndownload " .. dl .. "\nlang " .. (lang == "nl" and "nl" or "en"))
  if not ok then
    DCT.warn("cannot write download job: %s", tostring(e))
    pcall(cb, false, "cannot write to the mod's cache folder")
    return
  end
  -- Worst case: every redirect hop runs into the timeout, plus a worker start.
  local limit = (tonumber(cfg.timeout_s) or 15) * ((tonumber(cfg.max_redirects) or 3) + 1) + 30
  pending[id] = { key = key, t = os.time(), limit = limit, callbacks = { cb } }
  by_url[key] = id
  if not worker_alive() and (last_launch == nil or os.time() - last_launch >= 20) then launch() end
end

-- Reads the first line of the clipboard through the worker (Lua has no
-- clipboard access). cb(true, text) or cb(false, reason), later.
function M.clipboard(cb)
  seq = seq + 1
  local id = string.format("%d_%d", os.time(), seq)
  local ok, e = write_atomic(path("clip_" .. id .. ".req"), "")
  if not ok then
    pcall(cb, false, "cannot write to the mod's cache folder: " .. tostring(e))
    return
  end
  -- Should run since the save loaded; if it stopped, start it again (the game
  -- waits a few seconds once) and it picks up this request when it is up.
  if not worker_alive() and (last_launch == nil or os.time() - last_launch >= 20) then
    DCT.warn("download worker not running, starting it again")
    launch()
  end
  clips[id] = { t = os.time(), cb = cb }
end

-- name: "loading_en", "failed_nl", "empty_en_F", ...
function M.placeholder(name)
  local p = path("ui/v2_" .. name .. ".png")
  local f = io.open(p, "rb")
  if not f then return nil end
  f:close()
  return p
end

return M
