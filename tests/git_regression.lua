local function main()
  local api = vim.api
  local root = assert(vim.env.GLYPH_GIT_FIXTURE)
  local function command(...)
    return vim.system(vim.list_extend({ "git", "-C", root }, { ... }), { text = true }):wait()
  end
  local function git(...)
    local result = command(...)
    assert(result.code == 0, result.stderr)
    return (result.stdout:gsub("\n$", ""))
  end
  local function write(file, lines)
    assert(vim.fn.writefile(lines, root .. "/" .. file) == 0)
  end
  local function wait_for(fn, message)
    assert(vim.wait(6000, fn, 15), message .. "\n" .. vim.fn.execute("messages"))
  end
  require("glyph").setup({ mappings = { edit_commit = "<F5>" } })
  local function glyph(keys)
    api.nvim_feedkeys(vim.keycode(keys), "tx", false)
    wait_for(function() return not vim.w.glyph_opening and not vim.b.glyph_busy end, keys .. " timed out")
  end
  local function jump(part)
    for i, line in ipairs(api.nvim_buf_get_lines(0, 0, -1, false)) do
      if line:gsub("%s+", " "):find(part:gsub("%s+", " "), 1, true) then
        api.nvim_win_set_cursor(0, { i, 0 })
        return
      end
    end
    error("No Glyph row for " .. part)
  end

  git("init", "-b", "main")
  git("config", "user.name", "Glyph Fixture")
  git("config", "user.email", "glyph@example.invalid")
  git("config", "commit.gpgSign", "false")
  git("config", "core.hooksPath", root .. "/.git/hooks")
  vim.cmd.cd(vim.fn.fnameescape(root))

  -- Reset a single literal path on an unborn branch without touching the
  -- working copy or another path matched only by its glob interpretation.
  write("input[1].go", { "indexed" })
  write("input1.go", { "hook input" })
  git("add", "--", ".")
  write("input[1].go", { "working copy" })
  require("glyph").open()
  wait_for(function() return not vim.w.glyph_opening end, "Glyph did not open")
  jump("added      input[1].go")
  glyph("u")
  assert(git("ls-files") == "input1.go")
  assert(vim.fn.readfile(root .. "/input[1].go")[1] == "working copy")

  -- Git itself spawns the hook. It must inherit normal wildcard semantics,
  -- even if the Neovim process inherited pathspec overrides.
  write(".git/hooks/pre-commit", {
    "#!/bin/sh",
    'test -z "${GIT_LITERAL_PATHSPECS+x}" || exit 11',
    'test "$(git diff --cached --name-only -- \'*.go\')" = input1.go || exit 12',
    "touch .git/hook-wildcard-worked",
  })
  assert(vim.uv.fs_chmod(root .. "/.git/hooks/pre-commit", 448))
  local literal = vim.env.GIT_LITERAL_PATHSPECS
  vim.env.GIT_LITERAL_PATHSPECS = "1"
  glyph("<F5>")
  wait_for(function() return vim.bo.filetype == "gitcommit" end, "No Git commit editor")
  vim.env.GIT_LITERAL_PATHSPECS = literal
  assert(vim.uv.fs_stat(root .. "/.git/hook-wildcard-worked"))
  api.nvim_buf_set_lines(0, 0, 1, false, { "First commit" })
  vim.cmd.GlyphCommit()
  wait_for(function() return vim.bo.filetype == "glyph" and not vim.b.glyph_busy end, "No return to Status")
  assert(git("log", "-1", "--format=%s") == "First commit")
  assert(vim.uv.fs_unlink(root .. "/.git/hooks/pre-commit"))

  local lines = {}
  for i = 1, 30 do lines[i] = "base line " .. i end
  write("old.txt", lines)
  write("tracked.txt", lines)
  git("add", "--", "old.txt", "tracked.txt")
  git("commit", "-m", "Add text files")
  git("mv", "--", "old.txt", "new.txt")
  local renamed = vim.deepcopy(lines)
  renamed[15] = "edit in renamed destination"
  write("new.txt", renamed)
  glyph("R")
  jump("modified    old.txt → new.txt")
  glyph("s") -- old.txt deliberately absent
  assert(git("show", ":new.txt"):find("edit in renamed destination", 1, true))
  write("old.txt", { "unrelated new file at source path" })
  renamed[20] = "second edit in renamed destination"
  write("new.txt", renamed)
  glyph("R")
  jump("modified    old.txt → new.txt")
  glyph("s")
  assert(git("show", ":new.txt"):find("second edit in renamed destination", 1, true))
  assert(git("ls-files", "--", "old.txt") == "")
  jump("renamed    old.txt → new.txt")
  glyph("u")
  assert(git("show", ":old.txt") == table.concat(lines, "\n"))
  assert(git("ls-files", "--", "new.txt") == "")
  assert(vim.fn.readfile(root .. "/old.txt")[1] == "unrelated new file at source path")
  assert(vim.deep_equal(vim.fn.readfile(root .. "/new.txt"), renamed))

  -- User config can prefer zero context, but actionable hunks stay suitable
  -- for applying in either direction.
  git("restore", "--", "old.txt")
  assert(vim.uv.fs_unlink(root .. "/new.txt"))
  git("config", "diff.context", "0")
  local changed = vim.deepcopy(lines)
  changed[15] = "replacement"
  write("tracked.txt", changed)
  glyph("R")
  jump("modified    tracked.txt")
  glyph("<Tab>")
  jump("@@ -12,7 +12,7 @@")
  jump("+replacement")
  glyph("s")
  assert(git("show", ":tracked.txt") == table.concat(changed, "\n"))
  jump("modified    tracked.txt")
  glyph("<Tab>")
  jump("+replacement")
  glyph("u")
  assert(git("show", ":tracked.txt") == table.concat(lines, "\n"))
  assert(vim.deep_equal(vim.fn.readfile(root .. "/tracked.txt"), changed))
  git("restore", "--", "tracked.txt")

  -- A conflict resolution that differs from both parents triggers a
  -- combined patch in plain git show. Glyph asks for a unified patch.
  local side = vim.deepcopy(lines)
  git("switch", "-c", "side")
  side[15] = "side parent"
  write("tracked.txt", side)
  git("commit", "-am", "Side edit")
  git("switch", "main")
  side[15] = "main parent"
  write("tracked.txt", side)
  git("commit", "-am", "Main edit")
  assert(command("merge", "--no-edit", "side").code == 1)
  side[15] = "merged result"
  write("tracked.txt", side)
  git("add", "--", "tracked.txt")
  git("commit", "-m", "Merge resolved")
  assert(git("show", "--cc", "HEAD"):find("diff --cc tracked.txt", 1, true))
  glyph("R")
  jump("Merge resolved")
  glyph("<CR>")
  jump("+merged result")
  glyph("<CR>")
  assert(vim.fs.basename(api.nvim_buf_get_name(0)) == "tracked.txt")
  assert(api.nvim_win_get_cursor(0)[1] == 15)
end

local ok, err = xpcall(main, debug.traceback)
if not ok then
  vim.api.nvim_err_writeln(err)
  vim.cmd("cquit!")
else
  print("glyph git regressions passed")
  vim.cmd("qa!")
end
