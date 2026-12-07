local function main()
  local api = vim.api
  local uv = vim.uv
  local root = assert(uv.fs_realpath(assert(vim.env.GLYPH_COMMIT_FIXTURE)))
  local commit, git, backend = require("glyph.commit"), require("glyph.git"), require("glyph.backend")

  local function cli(...)
    local r = vim.system(vim.list_extend({ "git", "-C", root }, { ... }), { text = true }):wait()
    assert(r.code == 0, r.stderr)
    return vim.trim(r.stdout)
  end
  local function write(path, lines)
    assert(vim.fn.writefile(lines, root .. "/" .. path) == 0)
  end
  local function wait_for(fn, message)
    assert(vim.wait(8000, fn, 15), message .. "\n" .. vim.fn.execute("messages"))
  end
  local function open_status()
    require("glyph").open()
    wait_for(function() return vim.bo.filetype == "glyph" and not vim.w.glyph_opening end, "Status did not open")
    return api.nvim_get_current_win()
  end
  require("glyph").setup()
  local function press(keys)
    api.nvim_feedkeys(vim.keycode(keys), "tx", false)
  end
  local function start_commit()
    press("cc")
  end
  local function open_editor()
    start_commit()
    wait_for(function() return vim.bo.filetype == "gitcommit" end, "Git editor did not open")
  end
  local function cancel_editor()
    vim.cmd.GlyphCancel()
    wait_for(function() return not commit.in_progress(root) and not vim.b.glyph_busy end, "Draft did not close")
  end
  local function enter_message(subject)
    api.nvim_buf_set_lines(0, 0, -1, false, { subject })
    vim.cmd.GlyphCommit()
    wait_for(function() return not commit.in_progress(root) and not vim.b.glyph_busy end, "Git did not commit")
    assert(cli("log", "-1", "--format=%s") == subject)
  end

  cli("init", "-b", "main")
  cli("config", "user.name", "Glyph Fixture")
  cli("config", "user.email", "glyph@example.invalid")
  cli("config", "commit.gpgSign", "false")
  cli("config", "core.hooksPath", root .. "/.git/hooks")
  write("file.txt", { "initial" })
  cli("add", "--", "file.txt")
  cli("commit", "-m", "Initial")
  write("file.txt", { "staged change" })
  cli("add", "--", "file.txt")

  vim.cmd.cd(vim.fn.fnameescape(root))
  vim.keymap.set("n", "cc", "<Nop>") -- An unrelated global chord must not shadow Glyph.
  local first_win = open_status()
  assert(vim.fn.maparg("c", "n", false, true).nowait == 1)
  local function panel()
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
      local buf = api.nvim_win_get_buf(win)
      if vim.bo[buf].filetype == "glyph-help" then
        return win, table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
      end
    end
    error("Missing Glyph help panel")
  end
  local help_win, hints = panel()
  for _, key in ipairs({ "c", "l", "F" }) do
    assert(vim.fn.maparg(key, "n", false, true).nowait == 1, "Menu waits for " .. key)
  end
  assert(hints:find("Commit menu", 1, true))
  assert(not hints:find("Commit staged changes", 1, true) and not hints:find("Amend commit", 1, true))
  local original = cli("rev-parse", "HEAD")
  local select = vim.ui.select
  vim.ui.select = function() error("Commit keys must not open a picker") end
  press("c")
  assert(api.nvim_get_current_win() == help_win, "c did not reuse the help panel")
  local _, menu = panel()
  assert(menu:match("%f[%a]c%s+Commit staged changes"))
  assert(menu:match("%f[%a]a%s+Amend last commit"))
  press("c")
  wait_for(function() return vim.bo.filetype == "gitcommit" end, "Menu c did not open editor")
  assert(api.nvim_get_current_win() == first_win)
  cancel_editor()
  press("c")
  press("a")
  wait_for(function() return vim.bo.filetype == "gitcommit" end, "Menu a did not open amend editor")
  assert(api.nvim_buf_get_lines(0, 0, 1, false)[1] == "Initial")
  cancel_editor()
  open_editor()
  cancel_editor()
  assert(cli("rev-parse", "HEAD") == original)
  assert(cli("diff", "--cached", "--name-only") == "file.txt")
  vim.ui.select = select
  vim.cmd.vnew()
  local second_win = open_status()
  assert(first_win ~= second_win)
  api.nvim_set_current_win(first_win)
  local real_status, release_status = git.status, nil
  git.status = function(...)
    backend.ui(function(done) release_status = done end)
    return real_status(...)
  end
  start_commit()
  assert(release_status and commit.in_progress(root), "Worktree was not reserved while status yielded")
  git.status = real_status
  api.nvim_set_current_win(second_win)
  local notify, refusal = vim.notify, nil
  vim.notify = function(message, level, opts)
    if opts and opts.title == "glyph" and tostring(message):find("already opening", 1, true) then
      refusal = message
      return
    end
    return notify(message, level, opts)
  end
  start_commit()
  vim.notify = notify
  assert(refusal, "A concurrent commit was not rejected")
  assert(vim.bo.filetype == "glyph")
  api.nvim_set_current_win(first_win)
  release_status()
  wait_for(function() return vim.bo.filetype == "gitcommit" end, "Reserved window did not open editor")
  cancel_editor()
  api.nvim_win_close(second_win, true)

  -- Advance only the startup clock after a real hook has blocked before the
  -- editor. Both the hook and its child ignore TERM to exercise escalation.
  write(".git/hooks/pre-commit", {
    "#!/bin/sh", "trap '' TERM", "exec >/dev/null 2>&1", "sleep 120 &", "child=$!",
    "printf '%s %s\\n' \"$$\" \"$child\" > .git/stalled-hook", "wait \"$child\"",
  })
  assert(uv.fs_chmod(root .. "/.git/hooks/pre-commit", 448))
  local real_clock, advance = uv.hrtime, false
  uv.hrtime = function() return real_clock() + (advance and 61e9 or 0) end
  start_commit()
  wait_for(function() return uv.fs_stat(root .. "/.git/stalled-hook") ~= nil end, "Blocking hook did not start")
  local hook_pids = assert(vim.fn.readfile(root .. "/.git/stalled-hook")[1])
  advance = true
  wait_for(function() return not commit.in_progress(root) and not vim.b.glyph_busy end, "Timed-out commit still owns worktree")
  uv.hrtime = real_clock
  local function exited(pid)
    local r = vim.system({ "ps", "-o", "stat=", "-p", pid }, { text = true }):wait()
    return vim.trim(r.stdout or "") == "" or vim.trim(r.stdout):match("^Z") ~= nil
  end
  for pid in hook_pids:gmatch("%d+") do
    wait_for(function() return exited(pid) end, "Timed-out hook descendant is still running: " .. pid)
  end
  assert(not uv.fs_stat(root .. "/.git/index.lock"), "Timed-out commit left an index lock")
  assert(vim.bo.filetype == "glyph")
  assert(uv.fs_unlink(root .. "/.git/hooks/pre-commit"))
  open_editor()
  enter_message("After timeout")

  cli("switch", "-c", "side")
  write("file.txt", { "side change" })
  cli("add", "--", "file.txt")
  cli("commit", "-m", "Side")
  local second_parent = cli("rev-parse", "HEAD")
  cli("switch", "main")
  local first_parent, original_tree = cli("rev-parse", "HEAD"), cli("rev-parse", "HEAD^{tree}")
  cli("merge", "--no-ff", "--no-commit", "-s", "ours", "side")
  assert(cli("diff", "--cached", "--name-only") == "", "Fixture must have no staged file differences")
  open_editor()
  enter_message("Merge without a tree change")
  assert(cli("rev-list", "--parents", "-1", "HEAD"):find(first_parent .. " " .. second_parent, 1, true))
  assert(cli("rev-parse", "HEAD^{tree}") == original_tree)
end

local ok, err = xpcall(main, debug.traceback)
if not ok then
  vim.api.nvim_err_writeln(err)
  vim.cmd("cquit!")
else
  print("glyph commit regressions passed")
  vim.cmd("qa!")
end
