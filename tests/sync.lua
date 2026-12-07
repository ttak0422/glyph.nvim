local function main()
  local api = vim.api
  local base = assert(vim.env.GLYPH_SYNC_FIXTURE)
  local root, origin, upstream, source, occupied = base .. "/repo", base .. "/origin.git",
    base .. "/upstream.git", base .. "/source", base .. "/occupied"
  assert(vim.fn.mkdir(root, "p") == 1)
  local function git_at(dir, ...)
    local result = vim.system(vim.list_extend({ "git", "-C", dir }, { ... }), { text = true }):wait()
    assert(result.code == 0, result.stderr)
    return vim.trim(result.stdout)
  end
  local function git(...) return git_at(root, ...) end
  local function write(dir, file, lines)
    assert(vim.fn.writefile(lines, dir .. "/" .. file) == 0)
  end
  local function identity(dir)
    git_at(dir, "config", "user.name", "Glyph Fixture")
    git_at(dir, "config", "user.email", "glyph@example.invalid")
    git_at(dir, "config", "commit.gpgSign", "false")
  end
  git_at(base, "init", "--bare", origin)
  git_at(base, "init", "--bare", upstream)
  git("init", "-b", "topic")
  identity(root)
  write(root, "tracked.txt", { "base" })
  git("add", "tracked.txt")
  git("commit", "-m", "Base")
  local base_commit = git("rev-parse", "HEAD")
  git("remote", "add", "origin", origin)
  git("remote", "add", "upstream", upstream)
  git("branch", "unrelated")
  git("push", "origin", "refs/heads/unrelated")
  git("push", "-u", "upstream", "HEAD:refs/heads/main")
  git("config", "branch.topic.pushRemote", "origin")
  git("config", "remote.origin.push", "refs/heads/topic:refs/heads/unrelated")
  git("config", "push.followTags", "true")
  git("config", "push.autoSetupRemote", "true")

  git_at(base, "clone", "-b", "main", upstream, source)
  identity(source)
  write(source, "upstream.txt", { "new change from upstream" })
  git_at(source, "add", "upstream.txt")
  git_at(source, "commit", "-m", "Upstream advances")
  git_at(source, "push", "origin", "HEAD:refs/heads/main")
  local ahead = git_at(source, "rev-parse", "HEAD")
  git("worktree", "add", "-b", "occupied", occupied)

  local function keys(value)
    api.nvim_feedkeys(api.nvim_replace_termcodes(value, true, false, true), "tx", false)
  end
  local function wait_until(predicate, why)
    assert(vim.wait(10000, predicate, 15), why .. "\n" .. vim.fn.execute("messages"))
  end
  local function ready()
    wait_until(function() return not vim.w.glyph_opening and not vim.b.glyph_busy end, "glyph stayed busy")
  end
  local choice, expected_prompt, supplied_name, seen, messages = nil, nil, nil, {}, {}
  vim.ui.select = function(items, opts, done)
    assert(opts.prompt == expected_prompt, "Unexpected menu: " .. opts.prompt)
    seen = vim.tbl_map(opts.format_item, items)
    assert(choice == nil or vim.tbl_contains(seen, choice), ("Missing %s in %s"):format(tostring(choice), vim.inspect(seen)))
    for _, item in ipairs(items) do
      if opts.format_item(item) == choice then done(item); return end
    end
    done(nil)
  end
  local inputs = {}
  vim.ui.input = function(opts, done)
    if opts.prompt == "New branch name: " then
      done(supplied_name)
    else
      assert(opts.prompt:find("Remote ", 1, true) == 1)
      done(table.remove(inputs, 1))
    end
  end
  local notify = vim.notify
  vim.notify = function(msg, level, opts)
    if opts and opts.title == "glyph" then messages[#messages + 1] = tostring(msg) end
    notify(msg, level, opts)
  end
  local function run(key, prompt, selection)
    expected_prompt, choice, seen = prompt, selection, {}
    keys(key)
    ready()
    assert(#seen > 0, "Menu did not open: " .. prompt)
  end
  local function seen_msg(part)
    return vim.iter(messages):any(function(message) return message:find(part, 1, true) ~= nil end)
  end

  vim.cmd.cd(vim.fn.fnameescape(root))
  vim.cmd.enew()
  local win = api.nvim_get_current_win()
  require("glyph").open()
  assert(vim.wait(6000, function() return not vim.w.glyph_opening end, 15))
  wait_until(function() return vim.bo.filetype == "glyph" end, "<Leader>G did not open Glyph")
  ready()
  local status = api.nvim_get_current_buf()
  assert(api.nvim_buf_get_lines(status, 1, 2, false)[1]:find("topic", 1, true))

  supplied_name = "local-review"
  run("b", "Branch", "Create and switch to a new branch")
  assert(git("branch", "--show-current") == "local-review")
  run("b", "Branch", "Switch to topic")
  assert(git("branch", "--show-current") == "topic")
  run("b", "Branch", "Switch to occupied")
  assert(git("branch", "--show-current") == "topic" and seen_msg("already used by worktree"))
  run("b", "Branch", nil)
  assert(git("branch", "--show-current") == "topic")

  run("f", "Fetch from", "upstream")
  assert(git("rev-parse", "upstream/main") == ahead and git("rev-parse", "HEAD") == base_commit)
  keys("F")
  assert(vim.bo.filetype == "glyph-help"
    and table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("From upstream", 1, true))
  keys("u")
  ready()
  assert(git("rev-parse", "HEAD") == ahead and vim.uv.fs_stat(root .. "/upstream.txt"))
  run("b", "Branch", "Track upstream/main")
  assert(git("branch", "--show-current") == "main" and git("config", "branch.main.remote") == "upstream")
  run("b", "Branch", "Switch to topic")

  write(root, "new.txt", { "new content" })
  keys("g")
  ready()
  for i, line in ipairs(api.nvim_buf_get_lines(status, 0, -1, false)) do
    if line:find("new.txt", 1, true) then api.nvim_win_set_cursor(win, { i, 0 }); break end
  end
  keys("s")
  ready()
  assert(git("diff", "--cached", "--name-only") == "new.txt")
  local function editor(mode)
    keys(mode)
    wait_until(function() return vim.bo.filetype == "gitcommit" end, "No native Git editor")
    assert(api.nvim_get_current_win() == win)
  end
  local function submit(text)
    api.nvim_buf_set_lines(0, 0, 1, false, { text })
    keys(":wq<CR>")
    wait_until(function() return api.nvim_get_current_buf() == status end, "Did not return to Status")
    ready()
  end
  editor("cc")
  submit("Original message")
  local old = git("rev-parse", "HEAD")
  editor("ca")
  assert(api.nvim_buf_get_lines(0, 0, 1, false)[1] == "Original message")
  keys(":cq<CR>")
  wait_until(function() return api.nvim_get_current_buf() == status end, "Amend cancel did not return")
  ready()
  assert(git("rev-parse", "HEAD") == old)
  editor("ca")
  submit("Amended message")
  local tip = git("rev-parse", "HEAD")
  assert(tip ~= old and git("log", "-1", "--format=%s") == "Amended message")
  assert(git("rev-parse", "HEAD^") == ahead)
  git("tag", "-a", "do-not-push", "-m", "P0 single-branch test")

  local function origin_refs() return git_at(origin, "for-each-ref", "--format=%(refname)") end
  vim.ui.select = function() error("Transfers must not open a picker") end
  keys("P")
  assert(vim.bo.filetype == "glyph-help"
    and table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("To push remote", 1, true))
  keys("<Esc>")
  assert(origin_refs() == "refs/heads/unrelated")
  git("config", "branch.topic.pushRemote", "origin")
  git("config", "remote.origin.mirror", "true")
  keys("Pp")
  ready()
  assert(origin_refs() == "refs/heads/unrelated" and seen_msg("non-mirror remote"))
  git("config", "--unset", "remote.origin.mirror")
  keys("P")
  keys("p")
  ready()
  assert(git_at(origin, "rev-parse", "refs/heads/topic") == tip)
  assert(git_at(origin, "rev-parse", "refs/heads/unrelated") == base_commit)
  assert(origin_refs() == "refs/heads/topic\nrefs/heads/unrelated")
  assert(git_at(upstream, "rev-parse", "refs/heads/main") == ahead)
  assert(git("config", "branch.topic.remote") == "upstream" and git("config", "branch.topic.merge") == "refs/heads/main")

  keys("Fp")
  ready()
  assert(git("rev-parse", "HEAD") == tip and seen_msg("Pulled origin/topic"))
  inputs = { "origin", "explicit-topic" }
  keys("Pe")
  ready()
  assert(git_at(origin, "rev-parse", "refs/heads/explicit-topic") == tip)
  inputs = { "origin", "explicit-topic" }
  keys("Fe")
  ready()
  assert(seen_msg("Pulled origin/explicit-topic"))

  -- A competing upstream commit diverges. A pull may fetch but never merge or rebase.
  write(source, "diverged.txt", { "competing upstream" })
  git_at(source, "add", "diverged.txt")
  git_at(source, "commit", "-m", "Remote divergence")
  git_at(source, "push", "origin", "HEAD:refs/heads/main")
  local diverged = git_at(source, "rev-parse", "HEAD")
  keys("Fu")
  ready()
  assert(git("rev-parse", "HEAD") == tip and git("rev-parse", "upstream/main") == diverged)
  assert(seen_msg("Not possible to fast-forward") and not vim.uv.fs_stat(root .. "/diverged.txt"))
  keys("Pu")
  ready()
  assert(git_at(upstream, "rev-parse", "refs/heads/main") == diverged)
  assert(seen_msg("non-fast-forward") or seen_msg("rejected"))
  keys("q")
  ready()
end

local ok, err = xpcall(main, debug.traceback)
if not ok then
  vim.api.nvim_err_writeln(err)
  vim.cmd("cquit!")
else
  print("glyph P0 sync passed")
  vim.cmd("qa!")
end
