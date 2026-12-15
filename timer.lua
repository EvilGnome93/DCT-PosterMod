-- Repeating timers on the game thread, with a name in the log when one fails.
--
-- DCT.every runs on the game thread since ModKit 0.3.0 (before, its second
-- thread crashed the game, 14.12.2026). Since 0.5.2 it also waits until all mods
-- are loaded: until then mods load on another thread that shares the Lua state.
local M = {}

-- fn runs every `ms` on the game thread; it returns true to stop. An error is
-- logged and the timer goes on (DCT.every alone would stop it).
function M.every(ms, fn, label)
  DCT.every(ms, function()
    local ok, r = pcall(fn)
    if not ok then
      DCT.warn("timer %s: %s", tostring(label), tostring(r))
      return false
    end
    return r == true
  end)
end

return M
