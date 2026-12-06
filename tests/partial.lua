local function main()
  local api = vim.api
  local root = assert(vim.env.GLYPH_PARTIAL_FIXTURE)
  local function git(...)
    local result = vim.system(vim.list_extend({ "git", "-C", root }, { ... }), { text = true }):wait()
    assert(result.code == 0, result.stderr)
    return result.stdout:gsub("\n$", "")
  end
  local function write(file, lines)
    assert(vim.fn.writefile(lines, root .. "/" .. file) == 0)
  end
  local function keys(value)
    api.nvim_feedkeys(api.nvim_replace_termcodes(value, true, false, true), "tx", false)
    assert(vim.wait(6000, function() return not vim.w.glyph_opening and not vim.b.glyph_busy end, 15))
  end
  local function row(part)
    for i, line in ipairs(api.nvim_buf_get_lines(0, 0, -1, false)) do
      if line:find(part, 1, true) then return i end
    end
    error("Missing " .. part)
  end
  local function jump(part) api.nvim_win_set_cursor(0, { row(part), 0 }) end
  local function shown()
    if vim.bo.filetype == "glyph" then keys("q") end
    require("glyph").open()
    assert(vim.wait(6000, function() return not vim.w.glyph_opening end, 15))
    assert(vim.bo.filetype == "glyph")
  end
  local messages, notify = {}, vim.notify
  vim.notify = function(msg, level, opts)
    if opts and opts.title == "glyph" then messages[#messages + 1] = tostring(msg) end
    notify(msg, level, opts)
  end
  git("init", "-b", "partial")
  git("config", "user.name", "Glyph Fixture")
  git("config", "user.email", "glyph@example.invalid")
  git("config", "commit.gpgSign", "false")
  git("config", "core.quotePath", "true")
  local original = { "alpha", "remove one", "remove two", "bravo" }
  for i = 5, 24 do original[i] = "line " .. i end
  write("tracked.txt", original)
  write("empty.txt", {})
  git("add", ".")
  git("commit", "-m", "Baseline")
  local work = { "alpha", "add one", "add two", "bravo" }
  for i = 5, 24 do work[i] = original[i] end
  work[21] = "another hunk"
  write("tracked.txt", work)
  write("empty.txt", { "empty add one", "empty add two" })
  vim.cmd.cd(vim.fn.fnameescape(root))
  vim.cmd.enew()

  shown()
  jump("tracked.txt")
  keys("<Tab>")
  jump("+add one")
  keys("Vs")
  local staged = git("diff", "--cached", "--", "tracked.txt")
  assert(staged:find("+add one", 1, true) and not staged:find("+add two", 1, true))
  assert(not staged:find("-remove one", 1, true) and not staged:find("-remove two", 1, true))
  assert(vim.deep_equal(vim.fn.readfile(root .. "/tracked.txt"), work))

  -- Stage only one line of a previously untracked file, leaving its other
  -- contents unstaged and preserving the missing final newline.
  assert(vim.fn.writefile({ "new first", "new last" }, root .. "/新規 ファイル.txt", "b") == 0)
  shown()
  jump("新規 ファイル.txt")
  keys("<Tab>")
  jump("+new last")
  keys("Vs")
  assert(git("show", ":新規 ファイル.txt") == "new last")
  assert(git("diff", "--cached", "--", "新規 ファイル.txt"):find("No newline", 1, true))
  assert(vim.deep_equal(vim.fn.readfile(root .. "/新規 ファイル.txt", "b"), { "new first", "new last" }))

  -- Undo only one line of a staged new file, then undo its last staged
  -- line. The index entry disappears and the file stays intact on disk.
  git("add", "--", "新規 ファイル.txt")
  shown()
  jump("新規 ファイル.txt")
  keys("<Tab>")
  jump("+new last")
  keys("Vu")
  assert(git("show", ":新規 ファイル.txt") == "new first")
  jump("+new first")
  keys("Vu")
  assert(git("ls-files", "--", "新規 ファイル.txt") == "")
  assert(vim.deep_equal(vim.fn.readfile(root .. "/新規 ファイル.txt", "b"), { "new first", "new last" }))

  -- Unstage one addition while another addition and both removals stay staged.
  git("add", "tracked.txt")
  shown()
  jump("tracked.txt")
  keys("<Tab>")
  jump("+add two")
  keys("Vu")
  staged = git("diff", "--cached", "--", "tracked.txt")
  assert(staged:find("+add one", 1, true) and not staged:find("+add two", 1, true))
  assert(staged:find("-remove one", 1, true) and staged:find("-remove two", 1, true))
  jump("-remove two")
  keys("Vu")
  staged = git("diff", "--cached", "--", "tracked.txt")
  assert(staged:find("-remove one", 1, true) and not staged:find("-remove two", 1, true))
  assert(staged:find("+add one", 1, true))
  assert(vim.deep_equal(vim.fn.readfile(root .. "/tracked.txt"), work))

  -- Reverse the selection direction, covering both adjacent deletions and no additions.
  git("reset", "-q", "HEAD", "--", "tracked.txt")
  shown()
  jump("tracked.txt")
  keys("d")
  jump("-remove two")
  keys("Vks")
  staged = git("diff", "--cached", "--", "tracked.txt")
  assert(staged:find("-remove one", 1, true) and staged:find("-remove two", 1, true))
  assert(not staged:find("+add", 1, true))
  assert(vim.deep_equal(vim.fn.readfile(root .. "/tracked.txt"), work))
  keys("q")

  git("reset", "-q", "HEAD", "--", "tracked.txt")
  shown()
  jump("empty.txt")
  keys("<Tab>")
  jump("+empty add two")
  keys("vs")
  assert(git("show", ":empty.txt") == "empty add two")
  assert(vim.deep_equal(vim.fn.readfile(root .. "/empty.txt"), { "empty add one", "empty add two" }))

  jump("tracked.txt")
  keys("<Tab>")
  local first, last = row("+add one"), row("+another hunk")
  jump("+add one")
  keys(("V%djs"):format(last - first))
  assert(messages[#messages]:find("within one", 1, true))
  assert(git("diff", "--cached", "--", "tracked.txt") == "")

  jump(" bravo")
  keys("Vs")
  assert(messages[#messages]:find("at least one", 1, true))
  assert(git("diff", "--cached", "--", "tracked.txt") == "")

  work[2] = "edited after render"
  write("tracked.txt", work)
  jump("+add one")
  keys("Vs")
  assert(messages[#messages]:find("patch changed", 1, true))
  assert(git("diff", "--cached", "--", "tracked.txt") == "")

  -- Earlier hunks move the postimage by exactly one repeated block. A
  -- standalone patch must edit the intended occurrence, not an identical
  -- context block eight lines later (or earlier when unstaging).
  local blocks, shifted = {}, {}
  for i = 1, 64 do blocks[i] = ("block line %d"):format((i - 1) % 8 + 1) end
  for i = 1, 8 do shifted[i] = ("unique insertion %d"):format(i) end
  vim.list_extend(shifted, blocks)
  shifted[28] = "unique replacement"
  write("repeated.txt", blocks)
  git("add", "--", "repeated.txt")
  git("commit", "-m", "Repeated blocks", "--", "repeated.txt")
  write("repeated.txt", shifted)
  local selected = vim.deepcopy(blocks)
  selected[20] = shifted[28]
  for _, mapping in ipairs({ "s", "Vks" }) do
    git("reset", "-q", "HEAD", "--", "repeated.txt")
    shown()
    jump("repeated.txt")
    keys("<Tab>")
    jump("+unique replacement")
    keys(mapping)
    assert(git("show", ":repeated.txt") == table.concat(selected, "\n"), "Staged wrong repeated block: " .. mapping)
  end
  local insertion_only = vim.deepcopy(shifted)
  insertion_only[28] = blocks[20]
  for _, mapping in ipairs({ "u", "Vku" }) do
    git("add", "--", "repeated.txt")
    shown()
    jump("repeated.txt")
    keys("<Tab>")
    jump("+unique replacement")
    keys(mapping)
    assert(git("show", ":repeated.txt") == table.concat(insertion_only, "\n"), "Unstaged wrong repeated block: " .. mapping)
  end
  assert(vim.deep_equal(vim.fn.readfile(root .. "/repeated.txt"), shifted))

end

local ok, err = xpcall(main, debug.traceback)
if not ok then
  vim.api.nvim_err_writeln(err)
  vim.cmd("cquit!")
else
  print("glyph partial stage passed")
  vim.cmd("qa!")
end
