local function graph_symbols()
  local graph = require("glyph.graph")
  local char = vim.fn.nr2char
  local function row(text)
    local cells = {}
    for i, symbol in ipairs(vim.fn.split(text, [[\zs]])) do
      cells[i] = { symbol, symbol == " " and 0 or i }
    end
    return { graph_cells = cells }
  end
  -- The second connector crosses an unrelated lane. Its source still
  -- belongs to the merge two rows above, even with a gap in the graph.
  local rows = { row("◆"), row("├─╮"), row("├─╪─╮"), row("│ │ *"),
    row("│ ├─╯"), row("│ *"), row("├─╯"), row("*"), row("╎") }
  local rich, width = graph.render(rows, "kitty")
  assert(width == 5)
  assert(rich[3][1][1] == char(0xf5da) and rich[5][3][1] == char(0xf5db))
  assert(vim.deep_equal(rich[3][3], { "╪", "GlyphGraphLane3" }))
  assert(rich[8][1][1] == char(0xf5fb) and rich[9][1][1] == char(0xf5d4))
  local single = graph.render({ row("*") }, "kitty")
  assert(vim.deep_equal(single[1][1], { char(0xf5ef), "GlyphGraphNode" }))
  local plain = graph.render(rows, "unicode")
  assert(plain[1][1][1] == "◆" and plain[9][1][1] == "╎")
  local widths = vim.fn.getcellwidths()
  vim.fn.setcellwidths({ { 0xf5da, 0xf5da, 2 } })
  assert(vim.deep_equal(graph.render(rows, "kitty"), plain), "wide junction should fall back for all rows")
  vim.fn.setcellwidths(widths)
  local old_term = vim.env.TERM
  vim.env.TERM = "xterm-kitty"
  assert(vim.deep_equal(graph.render(rows, "auto"), plain), "headless UI should keep Unicode")
  vim.env.TERM = old_term
end

local function main()
  graph_symbols()
  local api = vim.api
  local root = assert(vim.env.GLYPH_LOG_FIXTURE)
  local function git(...)
    local out = vim.system(vim.list_extend({ "git", "-C", root }, { ... }), { text = true }):wait()
    assert(out.code == 0, out.stderr)
    return vim.trim(out.stdout)
  end
  local function write(path, contents)
    assert(vim.fn.writefile({ contents }, root .. "/" .. path) == 0)
  end
  local function keys(s)
    api.nvim_feedkeys(api.nvim_replace_termcodes(s, true, false, true), "tx", false)
    assert(vim.wait(6000, function() return not vim.w.glyph_opening and not vim.b.glyph_busy end, 10))
  end
  local function lines() return api.nvim_buf_get_lines(0, 0, -1, false) end
  local function find(part)
    for n, line in ipairs(lines()) do if line:find(part, 1, true) then return n end end
  end
  local function jump(part) api.nvim_win_set_cursor(0, { assert(find(part), part), 0 }) end

  git("init", "-b", "main")
  git("config", "user.name", "Glyph Fixture")
  git("config", "user.email", "glyph@example.invalid")
  git("config", "commit.gpgSign", "false")
  write("shared.txt", "base")
  git("add", ".")
  git("commit", "-m", "Base changes")
  git("switch", "-c", "side")
  write("side.txt", "on side")
  git("add", ".")
  git("commit", "-m", "Duplicate subject")
  local side = git("rev-parse", "HEAD")
  git("switch", "main")
  write("main.txt", "on main")
  git("add", ".")
  git("commit", "-m", "Duplicate subject")
  local main_tip = git("rev-parse", "HEAD")
  git("merge", "--no-ff", "side", "-m", "Merge branches")
  local epoch = tostring(os.time() - 5 * 3600 - 60)
  git("commit", "--amend", "--no-edit", "--author=日本語の著者 <author@example.invalid>", "--date=" .. epoch .. " +0900")
  vim.cmd.cd(vim.fn.fnameescape(root))
  vim.cmd.edit("main.txt")
  require("glyph").open()
  assert(vim.wait(6000, function() return not vim.w.glyph_opening end, 15))
  assert(vim.bo.filetype == "glyph", vim.fn.execute("messages"))
  local ns = api.nvim_get_namespaces().glyph
  local status_marks = api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })
  for _, mark in ipairs(status_marks) do assert(not (mark[4].hl_group or ""):match("^GlyphGraph")) end

  keys("ll")
  local merge = assert(find("Merge branches"))
  local merge_text = lines()[merge]
  assert(merge_text:find("日本語の著者", 1, true) and merge_text:sub(-2) == "5h" and not merge_text:find("Glyph Fixture"))
  local marks = api.nvim_buf_get_extmarks(0, ns, { merge - 1, 0 }, { merge - 1, -1 }, { details = true })
  local groups = vim.tbl_map(function(mark) return mark[4].hl_group end, marks)
  for _, mark in ipairs(marks) do
    if mark[4].hl_group == "GlyphCommitAuthor" then
      assert(merge_text:sub(mark[3] + 1, mark[4].end_col) == "日本語の著者")
    end
  end
  for _, group in ipairs({ "GlyphCommitHash", "GlyphCommitRefs", "GlyphCommitAuthor", "GlyphCommitDate" }) do
    assert(vim.tbl_contains(groups, group), vim.inspect(groups))
  end
  local graph_marks = api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })
  assert(vim.iter(graph_marks):any(function(mark) return (mark[4].hl_group or ""):match("^GlyphGraph") ~= nil end))
  local connector = vim.iter(graph_marks):find(function(mark)
    local line = lines()[mark[2] + 1]
    return (mark[4].hl_group or ""):match("^GlyphGraphLane") and not line:find("%x%x%x%x%x%x%x")
  end)
  assert(connector, "Expected a connector-only log row")
  -- Git can order the two parents differently when their timestamps tie.
  assert(find("◆") and find("├─╮") and (find("├─╯") or find("╰─┤")),
    "Merge nodes and connectors should be distinct")
  local hash_cols = {}
  for _, mark in ipairs(graph_marks) do
    if mark[4].hl_group == "GlyphCommitHash" then
      hash_cols[vim.fn.strdisplaywidth(lines()[mark[2] + 1]:sub(1, mark[3]))] = true
    end
  end
  assert(vim.tbl_count(hash_cols) == 1, "Commit hashes must share the graph column")
  for _, line in ipairs(lines()) do
    if (line:find("│", 1, true) or line:find("├", 1, true)) and not line:find("%x%x%x%x%x%x%x") then
      assert(line:sub(-1) ~= " ", "Connectors must not have trailing spaces")
    end
  end
  api.nvim_win_set_cursor(0, { connector[2] + 1, 0 })
  keys("<CR>")
  assert(find("Log · current HEAD") and not find("Commit ·"))
  for _, id in ipairs({ main_tip, side }) do
    jump(git("rev-parse", "--short", id))
    local expected = api.nvim_win_get_cursor(0)[1]
    keys("<CR>")
    assert(find("Commit · " .. id))
    keys("q")
    assert(api.nvim_win_get_cursor(0)[1] == expected)
  end

  local win = api.nvim_get_current_win()
  local function expected_width()
    local info = vim.fn.getwininfo(win)[1]
    return info.width - info.textoff - 1
  end
  local function assert_right(row, expected_age)
    local line = api.nvim_buf_get_lines(0, row - 1, row, false)[1]
    assert(line:sub(-#expected_age) == expected_age and vim.fn.strdisplaywidth(line) == expected_width(), line)
    local spans = api.nvim_buf_get_extmarks(0, ns, { row - 1, 0 }, { row - 1, -1 }, { details = true })
    local date = vim.iter(spans):find(function(mark) return mark[4].hl_group == "GlyphCommitDate" end)
    assert(date and line:sub(date[3] + 1, date[4].end_col) == expected_age, vim.inspect(spans))
  end
  local row = assert(find("Merge branches"))
  assert_right(row, "5h")
  api.nvim_win_set_cursor(win, { row, 0 })
  vim.cmd.vnew()
  local split = api.nvim_get_current_win()
  api.nvim_set_current_win(win)
  vim.wo[win].signcolumn = "yes"
  local function resize(width)
    api.nvim_win_set_width(win, width)
    -- Headless startup does not dispatch window-resize events on every redraw.
    api.nvim_exec_autocmds("WinResized", {})
    assert(vim.wait(3000, function()
      vim.cmd.redraw()
      local text = api.nvim_buf_get_lines(0, row - 1, row, false)[1]
      return vim.fn.strdisplaywidth(text) == expected_width()
    end), "History did not follow new width: " .. expected_width())
    assert(api.nvim_win_get_cursor(win)[1] == row)
    assert_right(row, "5h")
  end
  resize(44)
  assert(api.nvim_buf_get_lines(0, row - 1, row, false)[1]:find("…", 1, true))
  resize(64)
  api.nvim_win_close(split, true)
  resize(api.nvim_win_get_width(win))
  assert(find("Merge branches"))

  local function hl(name) return api.nvim_get_hl(0, { name = name, create = false }) end
  -- Glyph lanes must not collapse to the same color when a scheme uses
  -- monochrome diagnostic groups, nor overwrite an explicit lane override.
  api.nvim_set_hl(0, "Normal", { bg = "#222b40" })
  for _, name in ipairs({ "DiagnosticError", "DiagnosticOk", "DiagnosticWarn", "DiagnosticInfo",
    "Statement", "DiagnosticHint" }) do api.nvim_set_hl(0, name, { fg = "#bbbbbb" }) end
  api.nvim_exec_autocmds("ColorScheme", { group = "GlyphHighlights" })
  local seen = {}
  for i = 1, 6 do
    local c = hl("GlyphGraphLane" .. i).fg
    assert(c and c ~= 0xbbbbbb and not seen[c], vim.inspect(seen))
    seen[c] = true
  end
  local original = hl("GlyphGraphLane1").fg
  api.nvim_set_hl(0, "GlyphGraphLane2", { fg = "#112233" })
  api.nvim_set_hl(0, "Normal", { bg = "#fff5e2" })
  api.nvim_exec_autocmds("ColorScheme", { group = "GlyphHighlights" })
  assert(hl("GlyphGraphLane1").fg ~= original and hl("GlyphGraphLane2").fg == 0x112233)
  assert(hl("GlyphGraphMerge").bold and not hl("GlyphGraphNode").bold)

  local chosen
  vim.ui.select = function(items, opts, callback)
    assert(opts.prompt == "Log scope")
    for _, item in ipairs(items) do
      if opts.format_item(item) == chosen then callback(item); return end
    end
    error("Missing scope: " .. chosen)
  end
  chosen = "branch · side"
  keys("lo")
  assert(find("Log · branch · side") and find(git("rev-parse", "--short", side)))
  assert(not find("Merge branches") and not find(git("rev-parse", "--short", main_tip)))
  chosen = "File: main.txt"
  keys("lo")
  assert(find("Log · file · main.txt") and find(git("rev-parse", "--short", main_tip)))
  assert(not find(git("rev-parse", "--short", side)))
  keys("q")
  assert(find("Recent commits"))
  keys("q")

  local glyph = require("glyph")
  assert(not pcall(glyph.setup, { graph = "kitty" }))
  assert(not pcall(glyph.setup, { graph = { mode = "unknown" } }))
  glyph.setup({ graph = { mode = "kitty" } })
  glyph.open()
  assert(vim.wait(6000, function() return not vim.w.glyph_opening end, 15))
  keys("ll")
  local char = vim.fn.nr2char
  local tip = assert(find("Merge branches"))
  assert(vim.startswith(lines()[tip], char(0xf5f6) .. "    " .. git("rev-parse", "--short", "HEAD")))
  assert_right(tip, "5h")
  assert(lines()[tip + 1] == char(0xf5da) .. char(0xf5d0) .. char(0xf5d7))
  assert(find(char(0xf5fb)) and find(char(0xf5f9)))
  local rich_marks = api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })
  local hashes, merges = 0, 0
  for _, mark in ipairs(rich_marks) do
    local group = mark[4].hl_group
    if group == "GlyphCommitHash" then
      hashes = hashes + 1
      assert(hash_cols[vim.fn.strdisplaywidth(lines()[mark[2] + 1]:sub(1, mark[3]))])
    elseif group == "GlyphGraphMerge" then
      merges = merges + 1
      assert(mark[2] + 1 == tip and mark[3] == 0 and mark[4].end_col == #char(0xf5f6))
    end
  end
  assert(hashes == 4 and merges == 1)
  jump("Merge branches")
  keys("<CR>")
  assert(find("Commit · " .. git("rev-parse", "HEAD")))
  glyph.setup({ graph = { mode = "unicode" } })
  keys("q")
  assert(find(char(0xf5f6)) == tip)
  keys("q")
  assert(find("Recent commits") and not find(char(0xf5f6)))
  keys("q")
  glyph.open()
  assert(vim.wait(6000, function() return not vim.w.glyph_opening end, 15))
  keys("ll")
  assert(find("◆") and find("├─╮") and not find(char(0xf5f6)))
end

local ok, err = xpcall(main, debug.traceback)
if not ok then
  vim.api.nvim_err_writeln(err)
  vim.cmd("cquit!")
else
  print("glyph log integration passed")
  vim.cmd("qa!")
end
