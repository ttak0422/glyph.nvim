local api, uv = vim.api, vim.uv
local git = require("glyph.git")
local M, active = {}, {}

local function report(message)
  vim.notify(message, vim.log.levels.ERROR, { title = "glyph" })
end

local function read(path)
  local info = uv.fs_lstat(path)
  if not info or info.type ~= "file" then return nil end
  local fd = assert(uv.fs_open(path, "r", 0))
  local data, err = uv.fs_read(fd, info.size, 0)
  uv.fs_close(fd)
  return assert(data, err)
end

local function atomic_write(path, bytes)
  local fd, temp, err = uv.fs_mkstemp(path .. ".glyph-XXXXXX")
  assert(fd, temp or err)
  local count, write_err = uv.fs_write(fd, bytes, 0)
  local closed, close_err = uv.fs_close(fd)
  if count ~= #bytes or not closed then
    uv.fs_unlink(temp)
    error(write_err or close_err or "Incomplete file write", 0)
  end
  local ok, rename_err = uv.fs_rename(temp, path)
  if not ok then uv.fs_unlink(temp); error(rename_err, 0) end
end

local function stop_timer(c)
  if not c.timer then return end
  c.timer:stop()
  c.timer:close()
  c.timer = nil
end

local function decide(c, decision)
  if c.dir and not c.decision then
    atomic_write(c.dir .. "/decision", decision)
    c.decision = decision
  end
end

local function alive(c)
  return c.buf and api.nvim_buf_is_valid(c.buf) and api.nvim_buf_is_loaded(c.buf)
end

local function release(c)
  if active[c.root] == c then active[c.root] = nil end
end

local function return_to_view(c)
  release(c)
  if alive(c) then
    vim.bo[c.buf].modified = false
    if api.nvim_win_is_valid(c.win) and api.nvim_win_get_buf(c.win) == c.buf
      and api.nvim_buf_is_valid(c.view) then
      api.nvim_win_set_buf(c.win, c.view)
    end
    if alive(c) then api.nvim_buf_delete(c.buf, { force = true }) end
  end
  c.refresh()
end

local function save(c)
  if not alive(c) then error("Commit message buffer is no longer available", 0) end
  if c.decision then error("Git is finishing the commit", 0) end
  if read(c.path) ~= c.baseline then
    error("Git changed the message file outside glyph; your draft was left in the buffer", 0)
  end
  local bytes = table.concat(api.nvim_buf_get_lines(c.buf, 0, -1, false), "\n") .. "\n"
  atomic_write(c.path, bytes)
  c.baseline = bytes
  vim.bo[c.buf].modified = false
end

local start

local function submit(c)
  if c.decision then return end
  if git.snapshot(c.root) ~= c.snapshot or read(c.merge_path) ~= c.merge_head then
    error("HEAD, staged changes, or merge state moved. Draft kept; cancel and reopen to commit the new selection.", 0)
  end
  if not c.dir then
    start(c, true)
  elseif c.ready then
    save(c)
    decide(c, "commit")
    vim.bo[c.buf].modifiable = false
  end
end

function M.abbrev(lhs, rhs)
  if vim.fn.getcmdtype() == ":" and vim.fn.getcmdline() == lhs
      and vim.fn.getcmdpos() == #lhs + 1 then
    return rhs
  end
  return lhs
end

local function open_editor(c)
  local win = c.win
  if not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= c.view then
    decide(c, "cancel")
    error("Commit was cancelled because the original window changed", 0)
  end
  local existing = vim.fn.bufnr(c.path)
  if existing > 0 and api.nvim_buf_is_loaded(existing) then
    decide(c, "cancel")
    error("The Git commit message is already open in another buffer", 0)
  end
  api.nvim_win_call(win, function()
    vim.cmd.edit({ args = { vim.fn.fnameescape(c.path) }, mods = { keepalt = true } })
    c.buf = api.nvim_get_current_buf()
    local buf = c.buf
    vim.b[buf].glyph_commit = true
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].swapfile = false
    if vim.bo[buf].filetype ~= "gitcommit" then vim.bo[buf].filetype = "gitcommit" end
    api.nvim_buf_create_user_command(buf, "GlyphCommit", function() submit(c) end, {})
    api.nvim_buf_create_user_command(buf, "GlyphCancel", function()
      if c.decision then return end
      if c.dir then decide(c, "cancel") else return_to_view(c) end
    end, {})
    api.nvim_buf_create_user_command(buf, "GlyphCloseDraft", function()
      if vim.bo[buf].modified then error("Unsaved commit draft. Use :w or :cq.", 0) end
      vim.cmd.GlyphCancel()
    end, {})
    for lhs, rhs in pairs({ wq = "GlyphCommit", x = "GlyphCommit", cq = "GlyphCancel", q = "GlyphCloseDraft" }) do
      vim.cmd(("cnoreabbrev <buffer> <expr> %s v:lua.require'glyph.commit'.abbrev('%s','%s')"):format(lhs, lhs, rhs))
    end
    -- Handle literal commands too, e.g. when a command-line UI bypasses abbreviations.
    local cmdline = api.nvim_create_autocmd("CmdlineLeave", {
      pattern = ":",
      callback = function()
        if api.nvim_get_current_buf() ~= buf or vim.v.event.abort == true or vim.v.event.abort == 1 then return end
        local command = ({ wq = "GlyphCommit", x = "GlyphCommit", cq = "GlyphCancel", q = "GlyphCloseDraft" })[vim.trim(vim.fn.getcmdline())]
        if not command then return end
        vim.cmd("let v:event.abort = v:true")
        vim.schedule(function()
          if active[c.root] ~= c or not alive(c) then return end
          local ok, err = pcall(api.nvim_buf_call, buf, function() vim.cmd(command) end)
          if not ok then report(err) end
        end)
      end,
    })
    api.nvim_create_autocmd("BufWriteCmd", {
      buffer = buf,
      callback = function(event)
        if vim.fs.normalize(event.match) ~= c.path then error("Use :w to save this draft", 0) end
        save(c)
      end,
    })
    api.nvim_create_autocmd("QuitPre", {
      buffer = buf,
      callback = function()
        if active[c.root] == c then error("Use :GlyphCommit or :GlyphCancel in this buffer", 0) end
      end,
    })
    api.nvim_create_autocmd("BufWipeout", {
      buffer = buf,
      callback = function()
        api.nvim_del_autocmd(cmdline)
        if active[c.root] == c and not c.decision then
          if c.dir then decide(c, "cancel") else release(c) end
        end
      end,
    })
  end)
end

-- M.commit starts a detached POSIX process group so a hook and its
-- descendants receive the signal too. Give Git time to remove its own locks.
local function signal(process, name)
  if vim.fn.has("win32") == 0 then
    uv.kill(-process.pid, name)
  elseif not process:is_closing() then
    process:kill(name)
  end
end

local function stop_escalation(c)
  if not c.kill_timer then return end
  c.kill_timer:stop()
  c.kill_timer:close()
  c.kill_timer = nil
end

local function cancel_startup(c, process)
  -- Refuse the editor too if it races with the timeout.
  pcall(decide, c, "cancel")
  signal(process, "sigterm")
  c.kill_timer = assert(uv.new_timer())
  c.kill_timer:start(2000, 0, vim.schedule_wrap(function()
    if c.process ~= process or not c.kill_timer then return end
    stop_escalation(c)
    signal(process, "sigkill")
    if c.finish_cancel then
      local complete = c.finish_cancel
      c.finish_cancel = nil
      complete()
    end
  end))
end

start = function(c, retry)
  local run = vim.fn.stdpath("run")
  vim.fn.mkdir(run, "p", 448)
  c.dir = assert(uv.fs_mkdtemp(run .. "/glyph-XXXXXX"))
  local dir, started = c.dir, uv.hrtime()
  local function complete(result)
    stop_timer(c)
    stop_escalation(c)
    local decision, timed_out = c.decision, c.timed_out
    local success = result.code == 0 and result.signal == 0
    c.dir, c.decision, c.ready, c.process, c.timed_out = nil, nil, false, nil, nil
    vim.fn.delete(dir, "rf")
    if timed_out and retry and alive(c) and not success then
      -- The visible draft is still recoverable; only the hung attempt ended.
      vim.bo[c.buf].modifiable = true
    elseif success or decision == "cancel" or timed_out then
      return_to_view(c)
      if success then vim.notify(c.amend and "Commit amended" or "Commit created", vim.log.levels.INFO, { title = "glyph" }) end
    else
      if alive(c) then
        vim.bo[c.buf].modifiable = true
      else
        release(c)
      end
      local message = vim.trim((result.stderr or "") .. "\n" .. (result.stdout or ""))
      report(message ~= "" and message or "Git could not create the commit")
    end
  end
  local ok, handle = pcall(git.commit, c.root, c.helper, dir, c.amend, function(result)
    -- Git may exit while a TERM-resistant child has no inherited pipes left.
    -- Keep the reservation and bounded escalation until its group is clear.
    if c.kill_timer and vim.fn.has("win32") == 0 and uv.kill(-c.process.pid, 0) then
      c.finish_cancel = function() complete(result) end
    else
      complete(result)
    end
  end)
  if not ok then
    c.dir = nil
    vim.fn.delete(dir, "rf")
    error(handle, 0)
  end
  c.process = handle
  c.timer = assert(uv.new_timer())
  c.timer:start(0, 60, vim.schedule_wrap(function()
    if c.dir ~= dir or not c.timer then return end
    local ready = uv.fs_stat(dir .. "/ready")
    if not ready then
      if (uv.hrtime() - started) / 1e9 > 60 then
        stop_timer(c)
        c.timed_out = true
        cancel_startup(c, handle)
        report("Git did not open the commit editor within 60 seconds; cancelling the Git process")
      end
      return
    end
    stop_timer(c)
    local opened, err = pcall(function()
      local path = vim.fs.normalize(assert(read(dir .. "/ready")))
      if path ~= c.path then error("Git opened an unexpected message file", 0) end
      c.baseline = assert(read(c.path), "Git did not create a regular message file")
      c.ready = true
      if retry then
        if not alive(c) then error("Commit draft is no longer available", 0) end
        submit(c)
      else
        open_editor(c)
      end
    end)
    if not opened then
      if retry then
        -- Keep the existing draft when the retry could not be submitted.
        decide(c, "retry-failed")
      else
        decide(c, "cancel")
      end
      report(err)
    end
  end))
end

function M.in_progress(root)
  return active[root] ~= nil
end

function M.open(session, refresh, amend)
  local root = session.root
  if active[root] then
    local c = active[root]
    if c.amend ~= (amend == true) then error("Finish or cancel the open commit draft first", 0) end
    if alive(c) and api.nvim_win_is_valid(c.win) then
      api.nvim_set_current_win(c.win)
      api.nvim_win_set_buf(c.win, c.buf)
      return
    end
    error("A Git commit is already opening for this worktree", 0)
  end
  -- Reserve before status or snapshot can yield to another window.
  local c = { root = root, win = session.win, view = session.buf, refresh = refresh, amend = amend == true }
  active[root] = c
  local ok, err = pcall(function()
    local status = git.status(root)
    if #status.conflicts > 0 then error("Resolve conflicts before committing", 0) end
    local function git_path(name)
      return vim.fs.normalize((git.output(root, {
        "rev-parse", "--path-format=absolute", "--git-path", name,
      }):gsub("\n$", "")))
    end
    c.merge_path = git_path("MERGE_HEAD")
    c.merge_head = read(c.merge_path)
    if amend then
      git.output(root, { "rev-parse", "--verify", "HEAD" })
    elseif #status.staged == 0 and not c.merge_head then
      error("No staged changes to commit", 0)
    end
    c.helper = assert(api.nvim_get_runtime_file("bin/glyph-editor", false)[1], "glyph's Git editor helper is missing")
    c.path = git_path("COMMIT_EDITMSG")
    local existing = vim.fn.bufnr(c.path)
    if existing > 0 and api.nvim_buf_is_loaded(existing) then
      error("The Git commit message is already open", 0)
    end
    c.snapshot = git.snapshot(root)
    if not api.nvim_win_is_valid(c.win) or api.nvim_win_get_buf(c.win) ~= c.view then
      error("Commit was cancelled because the original window changed", 0)
    end
    start(c, false)
  end)
  if not ok then
    release(c)
    error(err, 0)
  end
end

api.nvim_create_autocmd("VimLeavePre", {
  callback = function()
    for _, c in pairs(active) do
      pcall(decide, c, "cancel")
      if c.process and not c.ready then pcall(signal, c.process, "sigterm") end
    end
  end,
})

return M
