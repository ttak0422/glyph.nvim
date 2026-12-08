local function main()
  local api = vim.api
  local root = assert(vim.env.GLYPH_SECTION_FIXTURE)
  local function git(...)
    local r = vim.system(vim.list_extend({ "git", "-C", root }, { ... }), { text = true }):wait()
    assert(r.code == 0, r.stderr)
    return vim.trim(r.stdout)
  end
  local function write(file, text)
    assert(vim.fn.writefile({ text }, root .. "/" .. file) == 0)
  end
  local function keys(key)
    api.nvim_feedkeys(vim.keycode(key), "tx", false)
    assert(vim.wait(8000, function() return not vim.w.glyph_opening and not vim.b.glyph_busy end, 15))
  end
  local function heading(name)
    for row, line in ipairs(api.nvim_buf_get_lines(0, 0, -1, false)) do
      if line == name then return row end
    end
    error("Missing heading " .. name)
  end
  local function at(name, key)
    api.nvim_win_set_cursor(0, { heading(name), 0 })
    keys(key)
  end

  git("init", "-b", "main")
  git("config", "user.name", "Glyph Fixture")
  git("config", "user.email", "glyph@example.invalid")
  write("file1", "original")
  write("removed", "original")
  git("add", ".")
  git("commit", "-m", "Baseline")
  write("file1", "not part of Untracked")
  assert(vim.uv.fs_unlink(root .. "/removed"))
  write("file[1]", "literal path")
  write("-new", "literal leading dash")
  vim.cmd.cd(vim.fn.fnameescape(root))
  require("glyph").open()
  assert(vim.wait(8000, function() return vim.bo.filetype == "glyph" and not vim.w.glyph_opening end, 15))
  at("Untracked (2)", "s")
  assert(git("diff", "--cached", "--name-only") == "-new\nfile[1]")
  assert(git("diff", "--name-only") == "file1\nremoved")
  assert(api.nvim_win_get_cursor(0)[1] == heading("Unstaged (2)"))
  at("Unstaged (2)", "s")
  assert(git("diff", "--cached", "--name-only") == "-new\nfile1\nfile[1]\nremoved")
  assert(api.nvim_win_get_cursor(0)[1] == heading("Staged (4)"))
  at("Staged (4)", "u")
  assert(git("diff", "--cached", "--name-only") == "")
  assert(vim.fn.readfile(root .. "/file1")[1] == "not part of Untracked")
  assert(vim.fn.readfile(root .. "/-new")[1] == "literal leading dash")
  assert(not vim.uv.fs_stat(root .. "/removed"))

  -- Do not include a file that appeared after this section was displayed.
  write("late", "not in displayed section")
  at("Untracked (2)", "s")
  assert(git("diff", "--cached", "--name-only") == "")
  keys("g")
  at("Untracked (3)", "s")
  assert(git("diff", "--cached", "--name-only") == "-new\nfile[1]\nlate")
  -- Replacing a tracked file with a directory creates an unstaged deletion
  -- and a separate untracked child. Neither staging entry point may mix them.
  git("reset", "-q", "HEAD")
  assert(vim.fn.mkdir(root .. "/removed") == 1)
  write("removed/new", "keep out of the index")
  keys("g")
  local row
  for i, line in ipairs(api.nvim_buf_get_lines(0, 0, -1, false)) do
    if line:match("deleted%s+removed$") then row = i break end
  end
  api.nvim_win_set_cursor(0, { assert(row, vim.fn.execute("messages")), 0 })
  keys("s")
  assert(git("diff", "--cached", "--name-status", "--no-renames") == "D\tremoved")
  assert(git("ls-files", "--others", "--exclude-standard", "--", "removed") == "removed/new")
  git("reset", "-q", "HEAD")
  keys("g")
  at("Unstaged (2)", "s")
  assert(git("diff", "--cached", "--name-status", "--no-renames") == "M\tfile1\nD\tremoved")
  assert(git("ls-files", "--others", "--exclude-standard", "--", "removed") == "removed/new")

end

local ok, err = xpcall(main, debug.traceback)
if not ok then
  vim.api.nvim_err_writeln(err)
  vim.cmd("cquit!")
else
  print("glyph section staging passed")
  vim.cmd("qa!")
end
