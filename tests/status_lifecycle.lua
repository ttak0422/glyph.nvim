local function main()
  local api = vim.api
  local root = assert(vim.env.GLYPH_STATUS_FIXTURE)
  local function git(...)
    local result = vim.system(vim.list_extend({ "git", "-C", root }, { ... }), { text = true }):wait()
    assert(result.code == 0, result.stderr)
  end
  local function write(file, value)
    assert(vim.fn.writefile({ value }, root .. "/" .. file) == 0)
  end
  local function wait_ready()
    assert(vim.wait(6000, function() return not vim.w.glyph_opening and not vim.b.glyph_busy end, 15),
      vim.fn.execute("messages"))
  end
  local function find(needle)
    for i, line in ipairs(api.nvim_buf_get_lines(0, 0, -1, false)) do
      if line:find(needle, 1, true) then return i end
    end
  end
  local function jump(needle)
    api.nvim_win_set_cursor(0, { assert(find(needle), needle), 0 })
  end
  local function keys(value)
    api.nvim_feedkeys(vim.keycode(value), "tx", false)
    wait_ready()
  end
  local function toggle(needle)
    jump(needle)
    keys("<Tab>")
  end
  git("init", "-b", "fixture")
  git("config", "user.name", "Glyph Fixture")
  git("config", "user.email", "glyph@example.invalid")
  git("config", "commit.gpgSign", "false")
  write("a.txt", "original one")
  write("b.txt", "original two")
  git("add", ".")
  git("commit", "-m", "Lifecycle baseline")
  write("a.txt", "new patch A")
  write("b.txt", "new patch B")
  vim.cmd.cd(vim.fn.fnameescape(root))

  vim.cmd.split()
  assert(vim.fn.exists(":Glyph") == 0, "The obsolete entry command is registered")
  if vim.env.GLYPH_PACKAGED == "1" then
    assert(not package.loaded.glyph and not package.loaded["glyph.view"], "Glyph loaded at startup")
    keys("<Space>G")
    assert(package.loaded.glyph and package.loaded["glyph.view"], "Glyph did not load on first keypress")
  else
    require("glyph").open()
  end
  wait_ready()
  local owner, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  assert(vim.bo.filetype == "glyph")
  local git_api = require("glyph.git")
  local status, diff = git_api.status, git_api.diff
  local requests, statuses = {}, 0
  git_api.status = function(...)
    statuses = statuses + 1
    return status(...)
  end
  git_api.diff = function(cwd, section, entry)
    requests[#requests + 1] = entry.path
    return diff(cwd, section, entry)
  end
  toggle("a.txt")
  assert(find("+new patch A"))
  toggle("b.txt")
  assert(find("+new patch A") and find("+new patch B"))
  toggle("+new patch A")
  assert(not find("+new patch A") and find("+new patch B") and find("Lifecycle baseline"))
  assert(statuses == 0 and vim.deep_equal(requests, { "a.txt", "b.txt" }), vim.inspect(requests))
  local heading = assert(find("Recent commits"))
  local ns = api.nvim_create_namespace("glyph")
  assert(#api.nvim_buf_get_extmarks(buf, ns, { heading - 1, 0 }, { heading - 1, -1 }, {}) > 0)
  jump("Lifecycle baseline")
  keys("<CR>")
  assert(find("Commit · "))
  keys("q")
  assert(find("Lifecycle baseline"))

  jump("a.txt")
  keys("<CR>")
  assert(api.nvim_get_current_buf() ~= buf and api.nvim_buf_is_valid(buf))
  vim.cmd.buffer(buf)
  assert(api.nvim_win_get_buf(owner) == buf)
  keys("<CR>")
  assert(api.nvim_win_get_buf(owner) ~= buf and api.nvim_buf_is_valid(buf))
  vim.cmd.close()
  assert(vim.wait(2000, function() return not api.nvim_buf_is_valid(buf) end, 15), "Hidden Glyph buffer leaked")

  require("glyph").setup({
    mappings = { help = "gh", refresh = "gr", close = "Q", stage = "S", stash = false },
  })
  require("glyph").open()
  wait_ready()
  assert(vim.bo.filetype == "glyph")
  for _, command in ipairs({ "GlyphHelp", "GlyphRefresh", "GlyphClose", "GlyphStageSelection" }) do
    assert(vim.fn.exists(":" .. command) == 0, command .. " is still registered")
  end
  assert(vim.fn.maparg("s", "n", false, true).buffer ~= 1)
  assert(vim.fn.maparg("z", "n", false, true).buffer ~= 1)
  local help_owner = api.nvim_get_current_win()
  local help_cursor = api.nvim_win_get_cursor(help_owner)
  local help_windows = #api.nvim_tabpage_list_wins(0)
  keys("gh")
  local panel = api.nvim_get_current_win()
  assert(vim.bo.filetype == "glyph-help" and find("gr") and find("Refresh") and not find("Stash"))
  assert(api.nvim_win_get_config(panel).relative == "", "Help is still floating")
  assert(api.nvim_win_get_position(panel)[1] > api.nvim_win_get_position(help_owner)[1])
  assert(api.nvim_win_get_width(panel) == api.nvim_win_get_width(help_owner))
  assert(#api.nvim_tabpage_list_wins(0) == help_windows)
  keys("gh")
  assert(vim.bo.filetype == "glyph" and api.nvim_get_current_win() == help_owner)
  assert(api.nvim_win_is_valid(panel) and vim.deep_equal(api.nvim_win_get_cursor(help_owner), help_cursor))
  keys("gr")
  toggle("a.txt")
  jump("+new patch A")
  keys("VS")
  assert(find("Staged (1)"))
  keys("Q")
  assert(vim.bo.filetype ~= "glyph" and not api.nvim_win_is_valid(panel))

  local glyph = require("glyph")
  assert(vim.deep_equal(vim.fn.sort(vim.tbl_keys(glyph)), { "open", "setup" }), "Unexpected public Lua API")
  assert(not pcall(glyph.setup, { mappings = { close = "g" } }))
  assert(not pcall(glyph.setup, { mappings = { unknown = "J" } }))
  local resolve = require("glyph.keymaps").resolve
  local defaults = resolve({})
  assert(defaults.help == "g?" and defaults.refresh == "g" and defaults.log == "ll" and defaults.pull_upstream == "Fu")
  local custom = resolve({ mappings = { help = "h", refresh = false } })
  assert(custom.help == "h" and not custom.refresh and custom.log == "ll")
  local routed = require("glyph.keymaps").via_menu
  assert(routed(defaults, "edit_commit"))
  assert(not routed(resolve({ mappings = { edit_commit = "<F5>" } }), "edit_commit"))
  assert(not routed(resolve({ mappings = { commit = false } }), "edit_commit"))
  assert(routed(resolve({ mappings = { commit = "<F5>", edit_commit = "<F5>c" } }), "edit_commit"))
  glyph.setup({ default_mappings = false, mappings = { help = "?" } })
  require("glyph").open()
  wait_ready()
  assert(vim.fn.maparg("s", "n", false, true).buffer ~= 1)
  keys("?")
  assert(vim.bo.filetype == "glyph-help" and not find("Refresh"))
  keys("<Esc>")
  assert(vim.bo.filetype == "glyph")

  local last_owner = api.nvim_get_current_win()
  keys("?")
  local help_buf = api.nvim_get_current_buf()
  api.nvim_win_close(last_owner, true)
  assert(vim.wait(2000, function() return not api.nvim_buf_is_valid(help_buf) end, 15), "Help outlived its owner")
  assert(vim.bo.filetype ~= "glyph-help")
end

local ok, err = xpcall(main, debug.traceback)
if not ok then
  vim.api.nvim_err_writeln(err)
  vim.cmd("cquit!")
else
  print("glyph status lifecycle passed")
  vim.cmd("qa!")
end
