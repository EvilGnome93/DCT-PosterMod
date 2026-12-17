-- Keys, asked from the game itself on the game thread, every frame.
--
-- Not with DCT.key, because that one also hears keys that are typed in a menu or the chat. And never with RegisterKeyBind:
-- UE4SS 4.0.0 runs key binds on a second thread that shares its Lua stack with the hooks of all mods, and a click that
-- also ran another mod's hook crashed the game (16.12.2026, UE4SS issue 1445).
local M = {}

-- Names in the settings (UE4SS names) -> names in the engine. Letters and F1..F12 are the same in both.
local NAMES = {
  SPACE = "SpaceBar", TAB = "Tab", RETURN = "Enter", BACKSPACE = "BackSpace",
  INS = "Insert", DEL = "Delete", HOME = "Home", END = "End", PAUSE = "Pause",
}
for i, n in ipairs({ "Zero", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine" }) do
  NAMES[tostring(i - 1)], NAMES[n:upper()] = n, n
end

-- The engine's name of a key from the settings, or nil when it is not known.
function M.engine_name(key)
  if key:match("^%u$") or key:match("^F[1-9]$") or key:match("^F1[0-2]$") then return key end
  return NAMES[key]
end

-- The question for pressed(), from an engine name.
function M.key(engine_name) return { KeyName = FName(engine_name) } end

-- True during the one frame in which the key went down. Menus and the chat get their keys first, so those don't count.
function M.pressed(pc, key)
  local ok, r = pcall(function() return pc:WasInputKeyJustPressed(key) end)
  return ok and r == true
end

return M
