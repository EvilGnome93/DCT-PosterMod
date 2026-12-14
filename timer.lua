-- Repeating timers on the game thread.
--
-- Not DCT.every / DCT.after: those use UE4SS LoopAsync / ExecuteWithDelay,
-- which run on a background thread and queue a new ExecuteInGameThread
-- function every tick. That races on the shared Lua registry (UE4SS issue
-- #1180): "Ref was not function" errors and a game crash on 14.12.2026.
-- LoopInGameThreadWithDelay (UE4SS 4.0) runs on the game thread and registers
-- its function once. Its return value does not stop it; CancelDelayedAction does.
local M = {}

if type(LoopInGameThreadWithDelay) == "function" then
  DCT.log("timers run on the game thread (LoopInGameThreadWithDelay)")
end

-- fn runs every `ms` on the game thread; it returns true to stop.
function M.every(ms, fn, label)
  if type(LoopInGameThreadWithDelay) ~= "function" then
    DCT.warn("LoopInGameThreadWithDelay missing, falling back to DCT.every for %s", tostring(label))
    return DCT.every(ms, fn)
  end
  local handle
  handle = LoopInGameThreadWithDelay(ms, function()
    local ok, r = pcall(fn)
    if not ok then
      DCT.warn("timer %s: %s", tostring(label), tostring(r))
    elseif r == true and handle ~= nil then
      pcall(CancelDelayedAction, handle)
      handle = nil
    end
  end)
  return handle
end

return M
