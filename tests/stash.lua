local function main()
  local api = vim.api
  local root = assert(vim.env.GLYPH_STASH_FIXTURE)
  local function git(...)
    local result = vim.system(vim.list_extend({ "git", "-C", root }, { ... }), { text = true }):wait()
    assert(result.code == 0, result.stderr)
    return vim.trim(result.stdout)
  end
  local function write(file, text)
    assert(vim.fn.writefile({ text }, root .. "/" .. file) == 0)
  end
  local function read(file)
    return table.concat(vim.fn.readfile(root .. "/" .. file), "\n")
  end
  local function stash_ids()
    local output = git("stash", "list", "--format=%H")
    return output == "" and {} or vim.split(output, "\n", { plain = true })
  end
  git("init", "-b", "stash-test")
  git("config", "user.name", "Glyph Fixture")
  git("config", "user.email", "glyph@example.invalid")
  git("config", "commit.gpgSign", "false")
  write("tracked.txt", "base")
  git("add", "tracked.txt")
  git("commit", "-m", "Base")
  write("tracked.txt", "included staged change")
  git("add", "tracked.txt")
  write("tracked.txt", "included unstaged change")
  write("untracked.txt", "included only by -u")

  local function keys(value)
    api.nvim_feedkeys(api.nvim_replace_termcodes(value, true, false, true), "tx", false)
  end
  local function ready()
    assert(vim.wait(10000, function() return not vim.w.glyph_opening and not vim.b.glyph_busy end, 15),
      "Glyph stayed busy\n" .. vim.fn.execute("messages"))
  end

  local steps, seen, input, after_pick, messages = {}, {}, nil, nil, {}
  vim.ui.select = function(items, opts, done)
    local step = table.remove(steps, 1)
    assert(step and opts.prompt == step.prompt, "Unexpected menu: " .. opts.prompt)
    if step.choice then
      for _, item in ipairs(items) do
        if opts.format_item(item) == step.choice then
          seen[#seen + 1] = step.choice
          if after_pick and #steps == 0 then after_pick() end
          done(item)
          return
        end
      end
      error("Missing choice " .. step.choice .. " from " .. vim.inspect(vim.tbl_map(opts.format_item, items)))
    end
    done(nil)
  end
  vim.ui.input = function(opts, done)
    assert(opts.prompt == "Stash message (optional): ")
    done(input)
  end
  local notify = vim.notify
  vim.notify = function(msg, level, opts)
    if opts and opts.title == "glyph" then messages[#messages + 1] = tostring(msg) end
    notify(msg, level, opts)
  end
  local function contains(fragment)
    return vim.iter(messages):any(function(message) return message:find(fragment, 1, true) ~= nil end)
  end
  local function stash(count, item, verb, operation)
    steps = { { prompt = ("Stash (%d saved)"):format(count), choice = item } }
    if verb then steps[#steps + 1] = { prompt = item, choice = verb } end
    after_pick = operation
    keys("z")
    ready()
    after_pick = nil
    assert(#steps == 0, "No stash menu for " .. tostring(item))
  end

  vim.cmd.cd(vim.fn.fnameescape(root))
  vim.cmd.enew()
  require("glyph").open()
  assert(vim.wait(6000, function() return not vim.w.glyph_opening end, 15))
  ready()
  assert(vim.bo.filetype == "glyph")
  local status = api.nvim_get_current_buf()

  stash(0, "Save tracked changes…") -- cancel the message prompt
  assert(#stash_ids() == 0 and read("tracked.txt") == "included unstaged change")
  input = "first"
  stash(0, "Save tracked changes…")
  local first = assert(stash_ids()[1])
  assert(read("tracked.txt") == "base" and git("diff", "--cached", "--name-only") == "")
  assert(read("untracked.txt") == "included only by -u")

  input = "second"
  stash(1, "Save including untracked files…")
  local second = assert(stash_ids()[1])
  assert(second ~= first and not vim.uv.fs_stat(root .. "/untracked.txt"))
  assert(vim.deep_equal(stash_ids(), { second, first }))
  assert(table.concat(api.nvim_buf_get_lines(status, 0, -1, false), "\n"):find("Working tree clean", 1, true))

  local first_label = "stash@{1}  On stash-test: first"
  stash(2, first_label, "Apply (keep stash)")
  assert(read("tracked.txt") == "included unstaged change")
  assert(git("show", ":tracked.txt") == "included staged change")
  assert(vim.deep_equal(stash_ids(), { second, first }))
  git("reset", "--hard", "HEAD")

  -- A changed stack makes the positional selector unsafe for Pop.
  stash(2, first_label, "Pop (remove on success)", function()
    write("tracked.txt", "concurrent")
    git("stash", "push", "-m", "concurrent")
  end)
  local concurrent = assert(stash_ids()[1])
  assert(vim.deep_equal(stash_ids(), { concurrent, second, first }))
  assert(read("tracked.txt") == "base" and contains("The stash list changed"))

  -- Pop a non-top entry and only remove that entry. A failed apply must retain it.
  write("untracked.txt", "do not overwrite")
  local second_label = "stash@{1}  On stash-test: second"
  stash(3, second_label, "Pop (remove on success)")
  assert(vim.deep_equal(stash_ids(), { concurrent, second, first }))
  assert(read("untracked.txt") == "do not overwrite")
  assert(vim.uv.fs_unlink(root .. "/untracked.txt"))
  stash(3, second_label, "Pop (remove on success)")
  assert(vim.deep_equal(stash_ids(), { concurrent, first }))
  assert(read("untracked.txt") == "included only by -u")
  assert(contains("Popped stash@{1}"))
  assert(api.nvim_get_current_buf() == status)
end

local ok, err = xpcall(main, debug.traceback)
if not ok then
  vim.api.nvim_err_writeln(err)
  vim.cmd("cquit!")
else
  print("glyph P1 stash passed")
  vim.cmd("qa!")
end
