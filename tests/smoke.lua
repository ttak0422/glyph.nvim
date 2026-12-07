local function main()
  local api = vim.api
  local root = assert(vim.env.GLYPH_FIXTURE)
  local function git(...)
    local result = vim.system(vim.list_extend({ "git", "-C", root }, { ... }), { text = true }):wait()
    assert(result.code == 0, result.stderr)
    return vim.trim(result.stdout)
  end
  local function write(path, lines)
    assert(vim.fn.writefile(lines, root .. "/" .. path) == 0)
  end
  local function has(value)
    for i, line in ipairs(api.nvim_buf_get_lines(0, 0, -1, false)) do
      if line:find(value, 1, true) then return i end
    end
  end
  local function jump(value)
    api.nvim_win_set_cursor(0, { assert(has(value), "Missing: " .. value), 0 })
  end
  local function type_keys(keys)
    api.nvim_feedkeys(api.nvim_replace_termcodes(keys, true, false, true), "tx", false)
  end
  local function wait_for(fn, message)
    assert(vim.wait(6000, fn, 15), message .. "\n" .. vim.fn.execute("messages"))
  end
  local function ready()
    wait_for(function() return not vim.w.glyph_opening and not vim.b.glyph_busy end, "glyph did not finish")
  end
  local function open_status()
    require("glyph").open()
    ready()
  end
  local function amend_message(text)
    api.nvim_buf_set_lines(0, 0, 1, false, { text })
  end
  local function split_count()
    return #vim.tbl_filter(function(win)
      return api.nvim_win_get_config(win).relative == ""
    end, api.nvim_tabpage_list_wins(0))
  end
  require("glyph").setup({ mappings = { edit_commit = "<F5>" } })
  local function open_commit()
    type_keys("<F5>")
    ready()
    wait_for(function() return vim.bo.filetype == "gitcommit" end, "No Git editor")
    assert(split_count() == 1)
  end

  git("init", "-b", "TEST-123_glyph")
  git("config", "user.name", "Glyph Fixture")
  git("config", "user.email", "glyph@example.invalid")
  git("config", "commit.gpgSign", "false")
  git("config", "core.hooksPath", root .. "/.git/hooks")
  local baseline, changes = {}, {}
  for i = 1, 25 do baseline[i] = "line " .. i; changes[i] = baseline[i] end
  baseline[4], changes[4] = "   ", "   "
  write("tracked.txt", baseline)
  git("add", "tracked.txt")
  git("commit", "-m", "Initial")
  local before = git("rev-parse", "HEAD")
  vim.cmd.cd(vim.fn.fnameescape(root))
  open_status()
  assert(has("Working tree clean") and has("Recent commits"))
  jump("Initial")
  type_keys("s")
  ready()
  type_keys("u")
  ready()
  type_keys("<CR>")
  ready()
  assert(has("Commit ·") and has("+line 1"))
  type_keys("q")
  ready()
  assert(has("Working tree clean") and has("Initial"))
  type_keys("q")
  ready()
  changes[2], changes[20] = "first change", "second change"
  write("tracked.txt", changes)
  write("- new.txt", { "new file" })
  write(".git/template", { "", "# template from git" })
  git("config", "commit.template", root .. "/.git/template")
  vim.cmd.cd(vim.fn.fnameescape(root))
  vim.cmd.edit("tracked.txt")
  local previous, win = api.nvim_get_current_buf(), api.nvim_get_current_win()

  open_status()
  local status = api.nvim_get_current_buf()
  assert(status ~= previous and api.nvim_get_current_win() == win)
  assert(has("Untracked (1)") and has("Unstaged (1)"))
  assert(has("▸ - new.txt") and has("▸ modified    tracked.txt"))
  assert(not has("??") and not has("Tab Diff") and not has("b Branch"))
  assert(vim.fn.maparg("?", "n", false, true).buffer ~= 1)
  jump("tracked.txt")
  local initial_cursor, initial_lines = api.nvim_win_get_cursor(win), api.nvim_buf_get_lines(status, 0, -1, false)
  local existing_help
  for _, other in ipairs(api.nvim_tabpage_list_wins(0)) do
    if vim.bo[api.nvim_win_get_buf(other)].filetype == "glyph-help" then existing_help = other end
  end
  assert(existing_help and api.nvim_get_current_win() == win, "Help did not open without taking focus")
  type_keys("g?")
  local help_win = api.nvim_get_current_win()
  assert(existing_help == help_win)
  local config = api.nvim_win_get_config(help_win)
  assert(config.relative == "" and api.nvim_win_get_position(help_win)[1] > api.nvim_win_get_position(win)[1])
  assert(vim.bo.filetype == "glyph-help" and has("Toggle inline diff") and has("Push"))
  type_keys("g?")
  assert(api.nvim_win_is_valid(help_win) and api.nvim_get_current_win() == win)
  assert(vim.deep_equal(initial_cursor, api.nvim_win_get_cursor(win)))
  assert(vim.deep_equal(initial_lines, api.nvim_buf_get_lines(status, 0, -1, false)))
  jump("- new.txt")
  local row = api.nvim_win_get_cursor(0)[1]
  type_keys("<Tab>")
  ready()
  assert(has("+new file"))
  jump("+new file")
  type_keys("<CR>")
  assert(vim.fs.basename(api.nvim_buf_get_name(0)) == "- new.txt")
  assert(api.nvim_get_current_win() == win and api.nvim_win_get_cursor(0)[1] == 1)
  vim.cmd("buffer #")
  assert(api.nvim_get_current_buf() == status)
  jump("+new file")
  type_keys("<Tab>")
  ready()
  assert(api.nvim_win_get_cursor(0)[1] == row and not has("+new file"))
  type_keys("s")
  ready()
  assert(git("diff", "--cached", "--name-only") == "- new.txt")
  assert(has("Staged (1)") and not has("Untracked ("))
  assert(has("▸ added       - new.txt"))
  local state = require("glyph.statusview").label
  local staged_and_dirty = { x = "A", y = "M" }
  assert(state("staged", staged_and_dirty) == "added" and state("worktree", staged_and_dirty) == "modified")
  assert(state("staged", { x = "R" }) == "renamed" and state("worktree", { y = "D" }) == "deleted")
  assert(state("conflicts", { x = "U", y = "U" }) == "both modified")
  jump("- new.txt")
  type_keys("u")
  ready()
  assert(git("diff", "--cached", "--name-only") == "")

  jump("tracked.txt")
  type_keys("<Tab>")
  ready()
  local function group_at(value)
    local line = assert(has(value))
    local marks = api.nvim_buf_get_extmarks(0, api.nvim_get_namespaces().glyph, { line - 1, 0 }, { line - 1, -1 }, { details = true })
    assert(#marks == 1, value)
    return marks[1][4].line_hl_group
  end
  assert(group_at("Unstaged") == "GlyphUnstaged")
  local recent = assert(has("Initial"))
  local recent_marks = api.nvim_buf_get_extmarks(0, api.nvim_get_namespaces().glyph,
    { recent - 1, 0 }, { recent - 1, -1 }, { details = true })
  assert(recent_marks[1][4].hl_group == "GlyphCommitHash")
  local groups = vim.tbl_map(function(mark) return mark[4].hl_group end, recent_marks)
  for _, group in ipairs({ "GlyphCommitRefs", "GlyphCommitAuthor", "GlyphCommitDate" }) do
    assert(vim.tbl_contains(groups, group), vim.inspect(groups))
  end
  local recent_text = api.nvim_buf_get_lines(0, recent - 1, recent, false)[1]
  assert(recent_text:find("Glyph Fixture", 1, true) and recent_text:find("%d+[mhdwMy]$"))
  local width = vim.fn.getwininfo(win)[1]
  assert(vim.fn.strdisplaywidth(recent_text) == width.width - width.textoff - 1)
  local blank_context = assert(has("line 3")) + 1
  assert(api.nvim_buf_get_lines(0, blank_context - 1, blank_context, false)[1] == "")
  for _, text in ipairs(api.nvim_buf_get_lines(0, 0, -1, false)) do
    assert(not text:match("^%s+$"), "Whitespace-only display row")
  end
  assert(group_at("+++ b/tracked.txt") == "GlyphDiffFile")
  assert(group_at("+first change") == "GlyphDiffAdd")
  assert(group_at("-line 2") == "GlyphDiffDelete")
  assert(group_at("@@ ") == "GlyphDiffHunk")
  assert(api.nvim_get_hl(0, { name = "GlyphDiffAdd" }).link == "DiffAdd")
  api.nvim_set_hl(0, "GlyphDiffAdd", { fg = "#ff0000" })
  api.nvim_exec_autocmds("ColorScheme", {})
  assert(api.nvim_get_hl(0, { name = "GlyphDiffAdd" }).fg == 0xff0000)
  jump("+second change")
  type_keys("<CR>")
  assert(api.nvim_get_current_buf() == previous and api.nvim_win_get_cursor(0)[1] == 20)
  vim.cmd("buffer #")
  assert(api.nvim_get_current_buf() == status)
  jump("+first change")
  type_keys("s")
  ready()
  assert(git("diff", "--cached"):find("+first change", 1, true))
  assert(git("diff", "--cached"):find("\n    \n", 1, true))
  assert(not git("diff", "--cached"):find("+second change", 1, true))
  assert(has("+second change") and not has("+first change"))
  local function current_line()
    return api.nvim_get_current_line()
  end
  assert(current_line():find("@@", 1, true) and api.nvim_win_get_cursor(0)[1] < has("+second change"))
  type_keys("s")
  ready()
  assert(git("diff", "--cached"):find("+second change", 1, true))
  assert(not current_line():find("tracked.txt", 1, true), "Cursor followed the last hunk to Staged")
  -- The expanded unstaged patch stays open while reviewing the staged hunk.
  jump("Staged")
  api.nvim_win_set_cursor(0, { api.nvim_win_get_cursor(0)[1] + 1, 0 })
  type_keys("<Tab>")
  ready()
  jump("+first change")
  type_keys("u")
  ready()
  assert(current_line():find("@@", 1, true) and api.nvim_win_get_cursor(0)[1] < has("+second change"))
  type_keys("u")
  ready()
  assert(git("diff", "--cached", "--name-only") == "")
  assert(not has("+first change") and not has("+second change"))
  jump("tracked.txt")
  type_keys("s")
  ready()

  write(".git/hooks/prepare-commit-msg", { "#!/bin/sh", "printf '%s' \"$2\" > .git/hook-source" })
  write(".git/hooks/commit-msg", { "#!/bin/sh", "touch .git/hook-rejected", "echo 'fixture denies commit' >&2", "exit 1" })
  for _, name in ipairs({ "prepare-commit-msg", "commit-msg" }) do vim.uv.fs_chmod(root .. "/.git/hooks/" .. name, 448) end
  open_commit()
  assert(has("# template from git"))
  if vim.env.GLYPH_PACKAGED == "1" then
    assert(api.nvim_buf_get_lines(0, 0, 1, false)[1] == "TEST-123 ")
    assert(vim.fn.maparg("<C-j>", "i"):find("goda-skk-enable", 1, true))
  end
  assert(vim.fn.readfile(root .. "/.git/hook-source")[1] == "template")
  amend_message("テスト commit")
  type_keys(":w<CR>")
  assert(git("rev-parse", "HEAD") == before)
  assert(vim.fn.readfile(root .. "/.git/COMMIT_EDITMSG")[1] == "テスト commit")
  type_keys(":wq<CR>")
  wait_for(function()
    return vim.bo.filetype == "gitcommit" and vim.bo.modifiable
      and vim.uv.fs_stat(root .. "/.git/hook-rejected")
  end, "Git hook failure did not return to editable draft")
  assert(has("テスト commit") and git("rev-parse", "HEAD") == before)
  write(".git/hooks/commit-msg", { "#!/bin/sh", "exit 0" })
  type_keys(":wq<CR>")
  wait_for(function() return api.nvim_get_current_buf() == status end, "Commit did not return to Status")
  assert(git("log", "-1", "--format=%s") == "テスト commit")
  wait_for(function() return has("Recent commits") and has("テスト commit") end, "Recent commits not refreshed")
  assert(api.nvim_get_current_win() == win and split_count() == 2)

  type_keys("l")
  assert(vim.bo.filetype == "glyph-help" and has("Current branch log") and has("Choose log scope"))
  type_keys("l")
  ready()
  assert(not has("Enter Commit details"))
  type_keys("g?")
  assert(vim.bo.filetype == "glyph-help" and has("Open commit details") and not has("Branch"))
  type_keys("q")
  assert(api.nvim_get_current_win() == win and api.nvim_get_current_buf() == status)
  jump("テスト commit")
  type_keys("<CR>")
  ready()
  assert(has("+first change") and has("+second change"))
  jump("+second change")
  type_keys("<CR>")
  assert(api.nvim_get_current_buf() == previous and api.nvim_win_get_cursor(0)[1] == 20)
  vim.cmd("buffer #")
  type_keys("q")
  ready()
  assert(api.nvim_buf_get_lines(0, api.nvim_win_get_cursor(0)[1] - 1, api.nvim_win_get_cursor(0)[1], false)[1]:find("テスト commit", 1, true))
  type_keys("q")
  ready()
  jump("- new.txt")
  type_keys("s")
  ready()
  open_commit()
  type_keys(":cq<CR>")
  wait_for(function() return api.nvim_get_current_buf() == status end, "Cancel did not return to Status")
  ready()
  assert(git("log", "-1", "--format=%s") == "テスト commit")
  assert(git("diff", "--cached", "--name-only") == "- new.txt")
  type_keys("q")
  ready()
  assert(api.nvim_get_current_buf() == previous and api.nvim_get_current_win() == win)

  write("a-next.txt", { "first consecutive file" })
  write("b-next.txt", { "second consecutive file" })
  open_status()
  jump("a-next.txt")
  type_keys("s")
  ready()
  assert(current_line():find("b-next.txt", 1, true), current_line())
  type_keys("s")
  ready()
  assert(git("diff", "--cached", "--name-only"):find("a-next.txt\nb-next.txt", 1, true))
  -- With an exhausted source section, another keypress must not stage an unrelated item.
  local staged_before = git("diff", "--cached", "--name-only")
  type_keys("s")
  ready()
  assert(staged_before == git("diff", "--cached", "--name-only"))
  jump("a-next.txt")
  type_keys("u")
  ready()
  assert(current_line():find("b-next.txt", 1, true), current_line())
  type_keys("u")
  ready()
  assert(git("diff", "--cached", "--name-only") == "- new.txt")
  type_keys("q")
  ready()

  local age = require("glyph.logview").age
  local day = 24 * 60 * 60
  for _, fixture in ipairs({
    { -60, "0m" }, { 3599, "59m" }, { 3600, "1h" }, { 24 * 3600, "1d" },
    { 6 * day, "6d" }, { 7 * day, "1w" }, { 29 * day, "4w" },
    { 30 * day, "1M" }, { 365 * day - 1, "12M" }, { 365 * day, "1y" },
  }) do assert(age("0", fixture[1]) == fixture[2], vim.inspect(fixture)) end
  local synthetic = require("glyph.diffview").lines({
    "diff --git a/example b/example",
    [[--- "a/tab	name.txt"]],
    [[+++ "b/tab	name.txt"]],
    "@@ -10,2 +10,2 @@",
    "-old", "+++ this is actual added text", " unchanged",
    "diff --git a/next b/next",
    "--- a/next", "+++ b/next",
    "@@ -4,1 +4,1 @@", "-old", "+new",
  })
  assert(synthetic[6].hl == "GlyphDiffAdd" and synthetic[6].line == 10 and synthetic[6].path == "tab	name.txt")
  assert(synthetic[7].line == 11 and synthetic[13].path == "next" and synthetic[13].line == 4)
end

local ok, err = xpcall(main, debug.traceback)
if not ok then
  vim.api.nvim_err_writeln(err)
  vim.cmd("cquit!")
else
  print("glyph smoke passed")
  vim.cmd("qa!")
end
