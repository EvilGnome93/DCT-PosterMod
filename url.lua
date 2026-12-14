-- URL checks for poster images. A URL can come from another player, so it is
-- untrusted. This is the first check (in the game); the download worker checks
-- again and also checks the addresses the host name resolves to.
local M = {}

-- RFC 3986 characters only. No space, quote, backslash, < > ^ ` { | } or
-- control characters.
local ALLOWED = "^[%w%-%._~:/%?#%[%]@!%$&'%(%)%*%+,;=%%]+$"

local BLOCKED_SUFFIX = { ".localhost", ".local", ".internal", ".lan", ".home.arpa", ".intranet", ".corp" }

function M.blocked_ipv4(a, b, c)
  return a == 0 or a == 10 or a == 127 or a >= 224
    or (a == 100 and b >= 64 and b <= 127)        -- carrier NAT
    or (a == 169 and b == 254)                     -- link-local
    or (a == 172 and b >= 16 and b <= 31)
    or (a == 192 and b == 168)
    or (a == 192 and b == 0 and (c == 0 or c == 2))
    or (a == 192 and b == 88 and c == 99)
    or (a == 198 and (b == 18 or b == 19))
    or (a == 198 and b == 51 and c == 100)
    or (a == 203 and b == 0 and c == 113)
end

-- Returns the cleaned URL, or nil and a short reason.
function M.check(url, max_len)
  if type(url) ~= "string" then return nil, "no URL" end
  url = url:match("^%s*(.-)%s*$")
  if url == "" then return nil, "empty" end
  if #url > max_len then return nil, "too long (max " .. max_len .. ")" end
  if not url:match(ALLOWED) then return nil, "invalid characters" end
  if url:gsub("%%%x%x", ""):find("%%") then return nil, "bad % escape" end

  local scheme, rest = url:match("^(%a[%w+.-]*)://(.*)$")
  if not scheme then return nil, "not a web address" end
  scheme = scheme:lower()
  if scheme ~= "http" and scheme ~= "https" then return nil, "only http and https" end

  local authority = rest:match("^([^/?#]*)")
  if authority:find("@", 1, true) then return nil, "user name in address" end
  if authority:find("[", 1, true) then return nil, "IPv6 addresses are not supported" end
  local host, port = authority:match("^([^:]*):(%d+)$")
  if not host then
    host = authority
    if host:find(":", 1, true) then return nil, "bad port" end
  end
  port = tonumber(port)
  if port and (port < 1 or port > 65535) then return nil, "bad port" end

  host = host:lower()
  if host == "" or #host > 253 or not host:match("^[%w%-%.]+$")
    or host:find("..", 1, true) or host:sub(1, 1) == "." or host:sub(1, 1) == "-" then
    return nil, "bad host name"
  end
  local h = host:gsub("%.$", "")
  if h == "localhost" then return nil, "blocked address" end
  for _, s in ipairs(BLOCKED_SUFFIX) do
    if h:sub(-#s) == s then return nil, "blocked address" end
  end
  -- Numeric hosts: only a plain dotted quad (no 127.1, 2130706433, 0x7f...).
  local last = h:match("([^.]+)$")
  if last:match("^%d+$") or last:match("^0x%x*$") then
    local a, b, c, d = h:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    if not a then return nil, "bad IP address" end
    for _, p in ipairs({ a, b, c, d }) do
      if #p > 1 and p:sub(1, 1) == "0" then return nil, "bad IP address" end
      if tonumber(p) > 255 then return nil, "bad IP address" end
    end
    if M.blocked_ipv4(tonumber(a), tonumber(b), tonumber(c)) then return nil, "blocked address" end
  end
  return url
end

-- Short form for logs and toasts.
function M.short(url, n)
  n = n or 60
  if #url <= n then return url end
  return url:sub(1, n - 3) .. "..."
end

return M
