local M = {}
local pending, threads, next_id = {}, {}, 0

function M.in_task()
  return threads[coroutine.running()] == true
end

local function resume(thread, ...)
  local ok, err = coroutine.resume(thread, ...)
  if not ok or coroutine.status(thread) == "dead" then threads[thread] = nil end
  if not ok then vim.notify(tostring(err), vim.log.levels.ERROR, { title = "glyph" }) end
end

function M.start(fn)
  local thread = coroutine.create(fn)
  threads[thread] = true
  resume(thread)
end

function M.event(id, ok, value)
  -- Resume on Neovim's main loop, not inside a Goda/Vimscript callback.
  vim.schedule(function()
    local thread = pending[id]
    if thread then
      pending[id] = nil
      resume(thread, ok, value)
    end
  end)
end

function M.ui(invoke)
  local thread = coroutine.running()
  assert(threads[thread], "glyph: UI operation outside a task")
  local called = false
  invoke(function(value)
    if called then return end
    called = true
    vim.schedule(function()
      if threads[thread] then resume(thread, value) end
    end)
  end)
  return coroutine.yield()
end

function M.await(method, ...)
  local thread = coroutine.running()
  assert(threads[thread], "glyph: backend operation outside a task")
  next_id = next_id + 1
  local id = next_id
  pending[id] = thread
  local ok, sent = pcall(vim.fn["glyph#notify"], method, { id, ... })
  if not ok or (sent ~= 1 and sent ~= true) then
    pending[id] = nil
    error(ok and "glyph: Go backend is unavailable" or sent, 0)
  end
  vim.defer_fn(function()
    if pending[id] then M.event(id, false, "Git request timed out") end
  end, method == "exec_remote" and 121000 or 9000)
  local success, value = coroutine.yield()
  if success ~= true and success ~= 1 then error(value, 0) end
  return value
end

function M.decode(record, key)
  if record[key .. "_b64"] then
    record[key] = vim.base64.decode(record[key .. "_b64"])
    record[key .. "_b64"] = nil
  end
  return record[key]
end

return M
