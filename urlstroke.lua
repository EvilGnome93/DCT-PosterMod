-- A poster's URL is stored as strokes on the front face of its board, sent
-- with the game's own whiteboard RPC. So the game replicates it to every player
-- and keeps it in the save (DecorState "WB1:"), with no network code of ours.
-- The strokes lie behind the image backing, so they are never seen with the mod.
--
-- The game ends a stroke after 48 points and one draw RPC takes at most 32
-- (measured 14.12.2026), so a URL is split into parts of at most 32 points,
-- one stroke (and one RPC) each. Every part:
--   point 1    1500,1501                     marker ("poster URL, v2")
--   point 2    1000 + len/32, 1000 + len%32  length of the whole URL
--   point 3    1100 + sum/32, 1100 + sum%32  checksum of the whole URL (0..1023)
--   point 4    1200 + part, 1300 + parts     part number (0-based) and count
--   point 5..  two characters each: x = 100 + c1 (+300 on every 2nd point, so
--              no two points in a row are equal), y = 100 + c2 (100 = none)
-- A poster tag stroke (see M.tag) is written before the parts.
-- Points are packed like the game's own: x = low 16 bits, y = high 16 bits, and
-- all values stay well inside the board's 0..2047 grid.
local M = {}

local MARK_X, MARK_Y = 1500, 1501
local MAX_POINTS = 32
local HEADER = 4
local CHARS = (MAX_POINTS - HEADER) * 2   -- 56 characters per part

local function pack(x, y) return (y << 16) | x end
local function unpack(v) return v & 0xFFFF, (v >> 16) & 0xFFFF end

local function checksum(s)
  local a, b = 1, 0
  for i = 1, #s do
    a = (a + s:byte(i)) % 1021
    b = (b + a) % 1021
  end
  return (a * 31 + b) % 1024
end

-- URL (ASCII, already checked) -> list of strokes, each a list of packed points.
function M.encode(url)
  local n = #url
  assert(n >= 1 and n <= 2047, "URL length")
  local parts = (n + CHARS - 1) // CHARS
  assert(parts <= 64, "URL too long")
  local ck = checksum(url)
  local strokes = {}
  for part = 0, parts - 1 do
    local pts = {
      pack(MARK_X, MARK_Y),
      pack(1000 + (n >> 5), 1000 + (n & 31)),
      pack(1100 + (ck >> 5), 1100 + (ck & 31)),
      pack(1200 + part, 1300 + parts),
    }
    local chunk = url:sub(part * CHARS + 1, (part + 1) * CHARS)
    local i = 0
    for k = 1, #chunk, 2 do
      local c1, c2 = chunk:byte(k), chunk:byte(k + 1) or 0
      assert(c1 < 128 and c2 < 128, "URL must be ASCII")
      pts[#pts + 1] = pack(100 + c1 + (i % 2) * 300, 100 + c2)
      i = i + 1
    end
    strokes[#strokes + 1] = pts
  end
  return strokes
end

function M.is_marker(v)
  local x, y = unpack(v)
  return x == MARK_X and y == MARK_Y
end

-- The poster tag: a 2-point stroke that says "this wall sign is a Poster", also
-- when it has no URL yet. Saves store Posters as ordinary wall signs (see
-- posters.lua), so after loading this tag (or a URL stroke) is how a Poster is
-- recognised. Its first point differs from the URL marker, so decode skips it.
local TAG = { pack(1500, 1502), pack(1502, 1500) }
function M.tag() return { TAG[1], TAG[2] } end
function M.is_tag(pts)
  return #pts == 2 and pts[1] == TAG[1] and pts[2] == TAG[2]
end

-- The layout: a 2-point stroke with the poster's size (percent, in steps of
-- 10) and shape (1..15). Several can pile up on a board; the newest counts.
--   v2  1500,1504  then 1600 + size/10, 1700 + shape
--   v1  1500,1503  then 1600 + size step (1 normal, 2 large, 3 XL, 4 small); 0.4.1 only
local LAYOUT = pack(1500, 1504)
local LAYOUT_V1 = pack(1500, 1503)
local V1_SIZES = { 100, 150, 200, 60 }
function M.layout(size_pct, shape_i)
  local tens = size_pct // 10
  assert(tens >= 1 and tens <= 50 and shape_i >= 1 and shape_i <= 15, "layout")
  return { LAYOUT, pack(1600 + tens, 1700 + shape_i) }
end
-- Returns size (percent), shape or nil.
function M.read_layout(pts)
  if #pts ~= 2 or (pts[1] ~= LAYOUT and pts[1] ~= LAYOUT_V1) then return nil end
  local x, y = unpack(pts[2])
  local a, shape_i = x - 1600, y - 1700
  if shape_i < 1 or shape_i > 15 then return nil end
  if pts[1] == LAYOUT_V1 then
    if not V1_SIZES[a] then return nil end
    return V1_SIZES[a], shape_i
  end
  if a < 1 or a > 50 then return nil end
  return a * 10, shape_i
end

-- One part -> header fields and its characters, or nil and a reason.
local function read_part(pts)
  if #pts < HEADER + 1 or not M.is_marker(pts[1]) then return nil, "not a poster stroke" end
  local x, y = unpack(pts[2])
  if x < 1000 or x > 1063 or y < 1000 or y > 1031 then return nil, "bad length" end
  local n = (x - 1000) * 32 + (y - 1000)
  x, y = unpack(pts[3])
  if x < 1100 or x > 1131 or y < 1100 or y > 1131 then return nil, "bad checksum field" end
  local ck = (x - 1100) * 32 + (y - 1100)
  x, y = unpack(pts[4])
  local part, parts = x - 1200, y - 1300
  if parts < 1 or parts > 64 or part < 0 or part >= parts then return nil, "bad part number" end
  local want = math.min(CHARS, n - part * CHARS)   -- characters in this part
  if want < 1 then return nil, "bad part number" end
  local need = (want + 1) // 2
  if #pts < HEADER + need then return nil, "incomplete" end
  local out = {}
  for i = 0, need - 1 do
    local px, py = unpack(pts[HEADER + 1 + i])
    local c1 = px - 100 - (i % 2) * 300
    local c2 = py - 100
    if c1 < 1 or c1 > 127 or c2 < 0 or c2 > 127 then return nil, "bad data" end
    out[#out + 1] = string.char(c1)
    if 2 * i + 2 <= want then
      if c2 < 1 then return nil, "bad data" end
      out[#out + 1] = string.char(c2)
    end
  end
  return { n = n, ck = ck, part = part, parts = parts, text = table.concat(out) }
end

-- strokes: list of { order = number, points = { packed... } } from one board.
-- Returns the newest complete URL, or nil and a reason ("incomplete" while a
-- write is still arriving).
function M.decode(strokes)
  local groups = {}
  local reason
  for _, s in ipairs(strokes) do
    if #s.points > 0 and M.is_marker(s.points[1]) then
      local p, why = read_part(s.points)
      if p then
        local key = p.n .. ":" .. p.ck .. ":" .. p.parts
        local g = groups[key]
        if not g then
          g = { n = p.n, ck = p.ck, parts = p.parts, got = {}, order = -1 }
          groups[key] = g
        end
        local have = g.got[p.part]
        if not have or s.order > have.order then g.got[p.part] = { order = s.order, text = p.text } end
        if s.order > g.order then g.order = s.order end
      else
        reason = reason or why
      end
    end
  end
  local best
  for _, g in pairs(groups) do
    local texts, complete = {}, true
    for part = 0, g.parts - 1 do
      local got = g.got[part]
      if not got then complete = false; break end
      texts[#texts + 1] = got.text
    end
    if complete then
      local url = table.concat(texts)
      if #url == g.n and checksum(url) == g.ck then
        if not best or g.order > best.order then best = { url = url, order = g.order } end
      else
        reason = reason or "checksum mismatch"
      end
    else
      reason = reason or "incomplete"
    end
  end
  if best then return best.url end
  return nil, reason
end

return M
