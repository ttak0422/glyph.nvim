local api = vim.api
local git = require("glyph.git")
local backend = require("glyph.backend")
local hunks = require("glyph.hunks")
local diffview = require("glyph.diffview")
local commit = require("glyph.commit")
local operations = require("glyph.operations")
local help = require("glyph.help")
local keymaps = require("glyph.keymaps")
local statusview = require("glyph.statusview")
local logview = require("glyph.logview")
local graph = require("glyph.graph")
local stash = require("glyph.stash")
local highlights = require("glyph.highlights")
local M, sessions, opening = {}, {}, {}

local function launch(fn, finished)
  backend.start(function()
    local ok, err = pcall(fn)
    if finished then finished() end
    if not ok then error(err, 0) end
  end)
end

local function in_view(s)
  return api.nvim_win_is_valid(s.win) and api.nvim_win_get_buf(s.win) == s.buf
end

local function action(s, fn)
  if s.busy then return end
  s.busy = true
  vim.b[s.buf].glyph_busy = true
  launch(fn, function()
    s.busy = false
    if api.nvim_buf_is_valid(s.buf) then vim.b[s.buf].glyph_busy = false end
  end)
end

local function add(lines, rows, text, value)
  lines[#lines + 1] = text
  rows[#lines] = value
end

local function rowmark(marks, row, group, col, stop)
  local opts = stop and { end_col = stop, hl_group = group } or { line_hl_group = group }
  marks[#marks + 1] = { row - 1, col or 0, opts }
end

local function history_width(s)
  local info = vim.fn.getwininfo(s.win)[1]
  return info and math.max(1, info.width - info.textoff - 1) or 1
end

local function history_row(lines, rows, history, item)
  add(lines, rows, item.text, item.id and item or nil)
  history[#history + 1] = { row = #lines, item = item }
end

local function history_marks(marks, row, spans)
  for _, mark in ipairs(spans) do rowmark(marks, row, mark.group, mark.col, mark.end_col) end
end

local function age_width(history)
  local width = 0
  for _, line in ipairs(history) do width = math.max(width, #(line.item.age or "")) end
  return width
end

local function append_patch(lines, rows, marks, patch, entry, section, prefix)
  local body = vim.split(patch:gsub("\n$", ""), "\n", { plain = true })
  local parsed, header = hunks.parse(body, section == "untracked" or section == "staged")
  local by_line = {}
  for _, hunk in ipairs(parsed) do
    for i = hunk.first, hunk.last do by_line[i] = hunk end
  end
  for i, info in ipairs(diffview.lines(body)) do
    local hunk = section ~= "conflicts" and entry and by_line[i] or nil
    -- Unified diff context uses a leading space even when the source line
    -- is blank. Render that row empty without changing its patch or identity.
    local display = body[i]:match("^%s*$") and "" or (prefix .. body[i]:gsub("%z", "\\x00"))
    add(lines, rows, display, {
      section = section, entry = entry, path = info.path, line = info.line,
      inline = prefix ~= "", hunk = hunk, header = header, patch = hunk and patch or nil,
      hunk_offset = hunk and i - hunk.first + 1 or nil,
    })
    if info.hl then rowmark(marks, #lines, info.hl) end
  end
end

local function file_label(section, entry, expanded)
  local path = (entry.old and git.visible(entry.old) .. " → " or "") .. git.visible(entry.path)
  local marker = expanded and "▾ " or "▸ "
  local status = statusview.label(section, entry)
  local prefix = status and (marker .. ("%-" .. (section == "conflicts" and 15 or 10) .. "s  "):format(status))
    or marker
  return prefix .. path, #prefix
end

local function append_inline(lines, rows, marks, root, section, entry)
  local ok, patch = pcall(git.diff, root, section, entry)
  if ok and patch ~= "" then
    append_patch(lines, rows, marks, patch, entry, section, "    ")
  else
    add(lines, rows, ok and "    No textual diff" or ("    Could not load diff: " .. git.visible(tostring(patch))),
      { inline = true, section = section, entry = entry })
    rowmark(marks, #lines, ok and "GlyphHint" or "GlyphConflict")
  end
end

local function file_row(rows, section, path, fallback)
  for i, row in pairs(rows) do
    if not row.inline and row.section == section and row.entry and row.entry.path == path then return i end
  end
  if fallback then
    for _, other in ipairs({ "worktree", "staged", "untracked", "conflicts" }) do
      local i = file_row(rows, other, path)
      if i then return i end
    end
  end
end

local function file_rows(rows, count, section)
  local result = {}
  for i = 1, count do
    local row = rows[i]
    if row and not row.inline and row.section == section and row.entry then
      result[#result + 1] = i
    end
  end
  return result
end

local function hunk_rows(rows, count, item)
  local result, previous = {}, nil
  for i = 1, count do
    local row = rows[i]
    if row and row.hunk and row.hunk ~= previous
      and row.section == item.section and row.entry.path == item.entry.path then
      result[#result + 1], previous = i, row.hunk
    end
  end
  return result
end

local function stage_anchor(s, item)
  local count = api.nvim_buf_line_count(s.buf)
  local ordinal, hunk_ordinal = 1, 1
  if s.page == "status" then
    for index, i in ipairs(file_rows(s.rows, count, item.section)) do
      if s.rows[i].entry.path == item.entry.path then ordinal = index; break end
    end
  end
  if item.hunk then
    for index, i in ipairs(hunk_rows(s.rows, count, item)) do
      if s.rows[i].hunk == item.hunk then hunk_ordinal = index; break end
    end
  end
  return function(rows, new_count)
    if item.hunk then
      local candidates = hunk_rows(rows, new_count, item)
      if #candidates > 0 then return candidates[math.min(hunk_ordinal, #candidates)] end
    end
    if s.page ~= "status" then return 3 end
    local files = file_rows(rows, new_count, item.section)
    if #files > 0 then return files[math.min(ordinal, #files)] end
    if item.section ~= "staged" then
      local other = item.section == "untracked" and "worktree" or "untracked"
      local candidates = file_rows(rows, new_count, other)
      if candidates[1] then return candidates[1] end
    end
    return 3
  end
end

local function view(s)
  if api.nvim_win_is_valid(s.win) and api.nvim_win_get_buf(s.win) == s.buf then
    return api.nvim_win_call(s.win, vim.fn.winsaveview)
  end
end

local function reflow_history(s)
  if not in_view(s) or not s.history or #s.history == 0 then return end
  local width = history_width(s)
  if s.history_width == width then return end
  local position = view(s)
  local marks = {}
  vim.bo[s.buf].modifiable = true
  for _, line in ipairs(s.history) do
    local text, spans = logview.layout(line.item, width, s.age_width)
    local row = line.row - 1
    local old = api.nvim_buf_get_lines(s.buf, row, row + 1, false)[1]
    api.nvim_buf_clear_namespace(s.buf, s.ns, row, row + 1)
    if text ~= old then api.nvim_buf_set_text(s.buf, row, 0, row, #old, { text }) end
    history_marks(marks, line.row, spans)
  end
  vim.bo[s.buf].modified, vim.bo[s.buf].modifiable = false, false
  for _, mark in ipairs(marks) do api.nvim_buf_set_extmark(s.buf, s.ns, unpack(mark)) end
  s.history_width = width
  if position then api.nvim_win_call(s.win, function() vim.fn.winrestview(position) end) end
end

local function render(s, restore, anchor)
  local lines, rows, marks, history_rows = {}, {}, {}, {}
  add(lines, rows, "glyph · " .. git.visible(vim.fs.basename(s.root)))
  rowmark(marks, 1, "GlyphTitle")
  if s.page == "status" then
    local data = git.status(s.root, true)
    add(lines, rows, git.visible(data.branch))
    rowmark(marks, #lines, "GlyphBranch")
    for _, section in ipairs({
      { "conflicts", "Conflicts", "GlyphConflict" },
      { "untracked", "Untracked", "GlyphUntracked" },
      { "worktree", "Unstaged", "GlyphUnstaged" },
      { "staged", "Staged", "GlyphStaged" },
    }) do
      local kind, label, hl = unpack(section)
      local live = {}
      if #data[kind] > 0 then
        add(lines, rows, "")
        add(lines, rows, ("%s (%d)"):format(label, #data[kind]), { section = kind, entries = data[kind] })
        rowmark(marks, #lines, hl)
        for _, entry in ipairs(data[kind]) do
          live[entry.path] = true
          local expanded = s.expanded[kind][entry.path]
          local label_text, prefix = file_label(kind, entry, expanded)
          add(lines, rows, label_text, { section = kind, entry = entry, hl = hl })
          rowmark(marks, #lines, hl, 0, prefix)
          if expanded then append_inline(lines, rows, marks, s.root, kind, entry) end
        end
      end
      for path in pairs(s.expanded[kind]) do
        if not live[path] then s.expanded[kind][path] = nil end
      end
    end
    if next(rows) == nil then
      add(lines, rows, "Working tree clean")
      rowmark(marks, #lines, "GlyphHint")
    end
    add(lines, rows, "")
    add(lines, rows, "Recent commits")
    rowmark(marks, #lines, "GlyphHeading")
    local history = data.history or {}
    if data.history_error then
      add(lines, rows, "  Could not load history: " .. git.visible(data.history_error))
      rowmark(marks, #lines, "GlyphConflict")
    elseif #history == 0 then
      add(lines, rows, "  No commits yet")
      rowmark(marks, #lines, "GlyphHint")
    else
      local now = os.time()
      for _, item in ipairs(history) do history_row(lines, rows, history_rows, logview.recent(item, now)) end
    end
  elseif s.page == "log" then
    local scope = s.detail or {}
    add(lines, rows, "Log · " .. git.visible(scope.label or "current HEAD"))
    rowmark(marks, #lines, "GlyphHeading")
    add(lines, rows, "")
    for _, item in ipairs(logview.rows(s.root, scope, s.graph_mode)) do
      history_row(lines, rows, history_rows, item)
    end
    if next(rows) == nil then
      add(lines, rows, "No commits yet")
      rowmark(marks, #lines, "GlyphHint")
    end
  else
    local d = s.detail
    local patch = d.id and git.show(s.root, d.id) or git.diff(s.root, d.section, d.entry)
    add(lines, rows, d.id and "Commit · " .. d.id or "Diff · " .. git.visible(d.entry.path))
    rowmark(marks, #lines, "GlyphHeading")
    add(lines, rows, "")
    append_patch(lines, rows, marks, patch, d.entry, d.section, "")
  end
  if not api.nvim_buf_is_valid(s.buf) then return end
  local width, max_age = history_width(s), age_width(history_rows)
  for _, line in ipairs(history_rows) do
    local text, spans = logview.layout(line.item, width, max_age)
    lines[line.row] = text
    history_marks(marks, line.row, spans)
  end
  s.history, s.history_width, s.age_width = history_rows, width, max_age
  vim.bo[s.buf].modifiable = true
  api.nvim_buf_set_lines(s.buf, 0, -1, false, lines)
  vim.bo[s.buf].modified = false
  vim.bo[s.buf].modifiable = false
  s.rows = rows
  api.nvim_buf_clear_namespace(s.buf, s.ns, 0, -1)
  for _, mark in ipairs(marks) do api.nvim_buf_set_extmark(s.buf, s.ns, unpack(mark)) end
  if restore and in_view(s) then
    if type(anchor) == "function" then
      local lnum = anchor(rows, #lines)
      restore.topline = math.max(1, restore.topline + lnum - restore.lnum)
      restore.lnum, restore.col, restore.curswant = lnum, 0, 0
    elseif anchor and anchor.entry and s.page == "status" then
      local lnum = file_row(rows, anchor.section, anchor.entry.path, true)
      if lnum then
        if anchor.inline and anchor.line then
          for i = lnum + 1, #lines do
            local candidate = rows[i]
            if not candidate or not candidate.inline then break end
            if candidate.line == anchor.line and (not anchor.hunk or candidate.hunk) then lnum = i; break end
          end
        end
        restore.topline = math.max(1, restore.topline + lnum - restore.lnum)
        restore.lnum = lnum
      end
    elseif anchor and anchor.id then
      for i, row in pairs(rows) do
        if row.id == anchor.id then
          restore.topline = math.max(1, restore.topline + i - restore.lnum)
          restore.lnum = i
          break
        end
      end
    end
    api.nvim_win_call(s.win, function() vim.fn.winrestview(restore) end)
  end
  if sessions[s.buf] then help.sync(s) end
end

local function enter(s, page, detail)
  local prior = { page = s.page, detail = s.detail, view = view(s), anchor = s.rows[api.nvim_win_get_cursor(s.win)[1]] }
  s.page, s.detail = page, detail
  local ok, err = pcall(render, s, { lnum = page == "detail" and 5 or 1, topline = 1 })
  if not ok then s.page, s.detail = prior.page, prior.detail; error(err, 0) end
  s.stack[#s.stack + 1] = prior
end

local function back(s)
  local prior = s.stack[#s.stack]
  if not prior then return end
  local page, detail = s.page, s.detail
  s.page, s.detail = prior.page, prior.detail
  local ok, err = pcall(render, s, prior.view, prior.anchor)
  if not ok then s.page, s.detail = page, detail; error(err, 0) end
  table.remove(s.stack)
end

local function selected(s)
  return s.rows[api.nvim_win_get_cursor(s.win)[1]]
end

local function show_log(s, scope)
  if s.page == "status" then
    enter(s, "log", scope)
  elseif s.page == "log" then
    local previous = s.detail
    s.detail = scope
    local ok, err = pcall(render, s, { lnum = 1, topline = 1 })
    if not ok then s.detail = previous; error(err, 0) end
  end
end

local function log_scope(s)
  if s.page ~= "status" and s.page ~= "log" then return end
  local item = selected(s)
  local file = item and item.entry and item.entry.path
  if not file and api.nvim_buf_is_valid(s.previous) then
    local filename = api.nvim_buf_get_name(s.previous)
    local root = vim.uv.fs_realpath(s.root) or s.root
    local path = vim.uv.fs_realpath(filename) or filename
    if vim.startswith(path, root .. "/") then file = path:sub(#root + 2) end
  end
  local items = {
    { label = "Current HEAD", scope = {} },
    { label = "File by repository-relative path…", ask = true },
  }
  if file then
    items[#items + 1] = { label = "File: " .. git.visible(file), scope = { path = file, label = "file · " .. file } }
  end
  local refs = git.output(s.root, { "for-each-ref", "--format=%(refname)%00%(symref)", "refs/heads", "refs/remotes" })
  for _, line in ipairs(vim.split(refs, "\n", { plain = true, trimempty = true })) do
    local ref, symref = line:match("^([^%z]+)%z(.*)$")
    if ref and symref == "" then
      local label = ref:gsub("^refs/heads/", "branch · "):gsub("^refs/remotes/", "remote · ")
      items[#items + 1] = { label = git.visible(label), scope = { ref = ref, label = label } }
    end
  end
  if not in_view(s) then return end
  local choice = backend.ui(function(done)
    vim.ui.select(items, { prompt = "Log scope", format_item = function(i) return i.label end }, done)
  end)
  if not choice or not in_view(s) then return end
  local scope = choice.scope
  if choice.ask then
    local path = backend.ui(function(done) vim.ui.input({ prompt = "Repository-relative file: " }, done) end)
    if not path or path == "" or not in_view(s) then return end
    if vim.iter(vim.split(path, "/", { plain = true })):any(function(part)
      return part == "" or part == "." or part == ".."
    end) then error("Use a file path relative to this repository", 0) end
    scope = { path = path, label = "file · " .. path }
  end
  show_log(s, scope)
end

local function open_file(s, item)
  local entry = (item and item.entry) or (s.detail and s.detail.entry)
  local relative = entry and entry.path or (item and item.path)
  if not relative then error("Select a file or a line in the patch", 0) end
  local path = s.root .. "/" .. relative
  local root = vim.uv.fs_realpath(s.root)
  local resolved = vim.uv.fs_realpath(path)
  local stat = resolved and vim.uv.fs_stat(resolved)
  if not stat or stat.type ~= "file" then
    error("File is not in the working tree: " .. git.visible(relative), 0)
  end
  if not root or not vim.startswith(resolved, root .. "/") then
    error("File resolves outside the working tree: " .. git.visible(relative), 0)
  end
  local buf = vim.fn.bufadd(path)
  api.nvim_cmd({ cmd = "buffer", args = { tostring(buf) } }, {})
  if api.nvim_win_get_buf(s.win) == buf then
    local line = math.min(item and item.line or 1, api.nvim_buf_line_count(buf))
    api.nvim_win_set_cursor(s.win, { line, 0 })
  end
end

local function apply_hunk(s, item, reverse, patch, zero_context)
  if git.diff(s.root, item.section, item.entry) ~= item.patch then
    error("The patch changed; refresh before staging or unstaging", 0)
  end
  local args = { "apply", "--cached", "--whitespace=nowarn" }
  if reverse then args[#args + 1] = "--reverse" end
  if zero_context then args[#args + 1] = "--unidiff-zero" end
  if not in_view(s) then return false end
  git.output(s.root, args, patch)
  return true
end

local function stage_selection(s, first, last, reverse)
  local a, b = s.rows[first], s.rows[last]
  local section = a and a.section
  if reverse and section ~= "staged" then
    error("Unstage selection from the Staged diff", 0)
  elseif not reverse and section == "staged" then
    error("These lines are already staged; use u to unstage", 0)
  end
  if not a or not b or not a.entry or not b.entry then
    error("Expand a file with Tab, then select changed lines inside its diff", 0)
  elseif not a.hunk or not b.hunk then
    error("Select changed lines (not the file heading); for unsupported diffs, use s or u on the file row", 0)
  elseif a.hunk ~= b.hunk then
    error("Select changed lines within one hunk; stage separate hunks one at a time", 0)
  end
  local origin = api.nvim_win_get_cursor(s.win)[1]
  local advance = stage_anchor(s, a)
  local patch, zero_context, apply_reverse = hunks.partial(a, a.hunk_offset, b.hunk_offset, reverse)
  if apply_hunk(s, a, apply_reverse, patch, zero_context) then
    local position = view(s)
    if not position then return end
    local anchor = position.lnum == origin and advance or s.rows[position.lnum]
    render(s, position, anchor)
  end
end

local function section_anchor(section)
  return function(rows, count)
    local fallback = section == "staged" and "worktree" or (section == "untracked" and "worktree" or "untracked")
    local headings = {}
    for i = 1, count do
      local row = rows[i]
      if row and row.entries then headings[row.section] = i end
    end
    return headings[section] or headings[fallback]
      or headings[section == "staged" and "untracked" or "staged"] or 3
  end
end

local function stage(s, reverse)
  local item = selected(s)
  if not item then return end
  local entry, section = item.entry, item.section
  if section == "conflicts" or reverse ~= (section == "staged") then return end
  local batch = s.page == "status" and item.entries
  if not batch and not entry then return end
  local origin = api.nvim_win_get_cursor(s.win)[1]
  local advance = batch and section_anchor(section) or stage_anchor(s, item)
  local function redraw()
    local position = view(s)
    if not position then return end
    local anchor = position.lnum == origin and advance or s.rows[position.lnum]
    render(s, position, anchor)
  end
  if batch then
    if not vim.deep_equal(git.status(s.root)[section], batch) then
      error("The selected section changed; refresh before staging or unstaging", 0)
    end
    if not in_view(s) then return end
    git.change_section(s.root, section, batch)
    redraw()
  elseif item.hunk then
    local patch, zero_context, apply_reverse = hunks.whole(item, reverse)
    if apply_hunk(s, item, apply_reverse, patch, zero_context) then redraw() end
  elseif s.page == "status" and not item.inline then
    local current = git.status(s.root)[section]
    if not vim.iter(current):any(function(candidate) return vim.deep_equal(candidate, entry) end) then
      error("The selected file changed; refresh before staging", 0)
    end
    if not in_view(s) then return end
    git.change_file(s.root, section, entry)
    redraw()
  end
end

local function toggle(s)
  local item = selected(s)
  if s.page ~= "status" or not item or not item.entry then return end
  local entry, section = item.entry, item.section
  local heading = file_row(s.rows, section, entry.path)
  if not heading then return end
  local state = s.expanded[section]
  local expand = not state[entry.path]
  local lines, inline, marks = {}, {}, {}
  local last = heading
  while s.rows[last + 1] and s.rows[last + 1].inline do last = last + 1 end
  if expand then append_inline(lines, inline, marks, s.root, section, entry) end
  if not in_view(s) then return end

  local position = view(s)
  local shift = #lines - (last - heading)
  local function moved(row)
    if row > last then return row + shift end
    return math.min(row, heading + #lines)
  end
  -- Replace only this file's block. Extmarks outside it move with their
  -- original lines; the Lua row lookup and history cache need the same shift.
  local adjusted = {}
  for row, value in pairs(s.rows) do
    if row <= heading or row > last then adjusted[moved(row)] = value end
  end
  for row, value in pairs(inline) do adjusted[heading + row] = value end
  for _, row in ipairs(s.history or {}) do row.row = moved(row.row) end
  local title, prefix = file_label(section, entry, expand)
  local header = s.rows[heading]
  api.nvim_buf_clear_namespace(s.buf, s.ns, heading - 1, last)
  vim.bo[s.buf].modifiable = true
  -- Insert/delete the inline rows separately so the next section's marks
  -- stay attached when the patch grows or shrinks.
  api.nvim_buf_set_lines(s.buf, heading, last, false, lines)
  api.nvim_buf_set_text(s.buf, heading - 1, 0, heading - 1,
    #api.nvim_buf_get_lines(s.buf, heading - 1, heading, false)[1], { title })
  vim.bo[s.buf].modified, vim.bo[s.buf].modifiable = false, false
  api.nvim_buf_set_extmark(s.buf, s.ns, heading - 1, 0, { hl_group = header.hl, end_col = prefix })
  for _, mark in ipairs(marks) do
    api.nvim_buf_set_extmark(s.buf, s.ns, heading + mark[1], mark[2], mark[3])
  end
  state[entry.path] = expand or nil
  s.rows = adjusted
  position.lnum, position.topline = moved(position.lnum), moved(position.topline)
  api.nvim_win_call(s.win, function() vim.fn.winrestview(position) end)
end

local function close(s)
  help.hide(s)
  local old = s.previous
  if not old or not api.nvim_buf_is_valid(old) then old = api.nvim_create_buf(true, false) end
  api.nvim_win_set_buf(s.win, old)
  if s.previous_view and old == s.previous then vim.fn.winrestview(s.previous_view) end
  if api.nvim_buf_is_valid(s.buf) then api.nvim_buf_delete(s.buf, { force = true }) end
end

function M.setup(opts)
  highlights.apply()
  vim.validate("opts", opts, "table", true)
  opts = opts or {}
  M.keys, M.graph_mode = keymaps.resolve(opts), graph.resolve_mode(opts.graph)
end

local function open(win, original)
  highlights.apply()
  local previous_view = vim.fn.winsaveview()
  if sessions[original] then
    local session = sessions[original]
    if session.win ~= win then error("Open glyph from a normal buffer in this window", 0) end
    return action(session, function() render(session, view(session)) end)
  end
  local cwd = vim.fn.getcwd()
  local filename = api.nvim_buf_get_name(original)
  local parent = vim.fs.dirname(filename)
  if vim.bo[original].buftype == "" and filename ~= "" and parent and vim.fn.isdirectory(parent) == 1 then cwd = parent end
  local root = git.root(cwd)
  if not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= original then return end
  local s = {
    root = root, win = win, previous = original, previous_view = previous_view,
    buf = api.nvim_create_buf(false, true), page = "status", stack = {},
    keys = M.keys or keymaps.resolve({}),
    graph_mode = M.graph_mode or "auto",
    ns = api.nvim_create_namespace("glyph"),
    expanded = { conflicts = {}, untracked = {}, worktree = {}, staged = {} },
  }
  local buf = s.buf
  local ok, err = pcall(function()
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].filetype = "glyph"
    api.nvim_buf_set_name(buf, "glyph://" .. buf .. "/" .. vim.fs.basename(root))
    render(s)
    if not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= original then
      api.nvim_buf_delete(buf, { force = true })
      return
    end
    api.nvim_win_set_buf(win, buf)
  end)
  if not ok then api.nvim_buf_delete(buf, { force = true }); error(err, 0) end
  if not api.nvim_buf_is_valid(buf) then return end
  sessions[buf] = s
  reflow_history(s)
  api.nvim_create_autocmd("BufWipeout", { buffer = buf, callback = function()
    sessions[buf] = nil
    vim.schedule(function() help.hide(s) end)
  end })
  local function edit_commit(amend)
    if s.page ~= "status" or not in_view(s) then return end
    commit.open(s, function()
      if api.nvim_buf_is_valid(s.buf) then action(s, function() render(s, view(s)) end) end
    end, amend)
  end
  local function operate(kind, destination)
    if s.page ~= "status" or not in_view(s) then return end
    if commit.in_progress(s.root) then error("Finish or cancel the open commit draft first", 0) end
    local args, success = operations[kind](s.root, function() return in_view(s) end, destination)
    if not args then return end
    if commit.in_progress(s.root) then error("Finish or cancel the open commit draft first", 0) end
    local ok, result = pcall(git.output, s.root, args)
    -- A network operation can have reached Git even if no success reply came back.
    if in_view(s) then
      local refreshed, refresh_error = pcall(render, s, view(s))
      if not refreshed then vim.notify(tostring(refresh_error), vim.log.levels.WARN, { title = "glyph" }) end
      if kind == "branch" or kind == "pull" then vim.cmd.checktime() end
    end
    if not ok then error(result, 0) end
    vim.notify(success, vim.log.levels.INFO, { title = "glyph" })
  end
  local actions
  local function menu(name)
    if s.page ~= "status" and not (name == "log_menu" and s.page == "log") then return end
    help.menu(s, name, function(key) action(s, actions[key]) end)
  end
  actions = {
    help = function() help.open(s) end,
    open = function()
      local item = selected(s)
      if s.page == "detail" then
        open_file(s, item)
      elseif item and item.entry then
        open_file(s, item)
      elseif item and item.id then
        enter(s, "detail", item)
      end
    end,
    diff = function()
      local item = selected(s)
      if s.page == "status" and item and item.entry then enter(s, "detail", item) end
    end,
    toggle_diff = function() toggle(s) end,
    log = function() show_log(s, {}) end,
    log_menu = function() menu("log_menu") end,
    log_scope = function() log_scope(s) end,
    stash = function()
      if s.page ~= "status" or not in_view(s) then return end
      if commit.in_progress(s.root) then error("Finish or cancel the open commit draft first", 0) end
      local ok, attempted = pcall(stash.open, s.root, function()
        return in_view(s) and not commit.in_progress(s.root)
      end)
      if in_view(s) and (not ok or attempted) then
        local refreshed, err = pcall(render, s, view(s))
        if not refreshed then vim.notify(tostring(err), vim.log.levels.WARN, { title = "glyph" }) end
        vim.cmd.checktime()
      end
      if not ok then error(attempted, 0) end
    end,
    refresh = function() render(s, view(s), selected(s)) end,
    stage = function() stage(s, false) end,
    unstage = function() stage(s, true) end,
    edit_commit = function() edit_commit(false) end,
    amend = function() edit_commit(true) end,
    commit = function() menu("commit") end,
    branch = function() operate("branch") end,
    fetch = function() operate("fetch") end,
    pull = function() menu("pull") end,
    pull_upstream = function() operate("pull", "upstream") end,
    pull_push_remote = function() operate("pull", "push_remote") end,
    pull_elsewhere = function() operate("pull", "elsewhere") end,
    push = function() menu("push") end,
    push_upstream = function() operate("push", "upstream") end,
    push_push_remote = function() operate("push", "push_remote") end,
    push_elsewhere = function() operate("push", "elsewhere") end,
    close = function() if s.page == "status" then close(s) else back(s) end end,
  }
  local function owned()
    if api.nvim_get_current_win() ~= s.win or not in_view(s) then
      error("Use glyph in the window that opened it", 0)
    end
  end
  local function bind(name, callback, nowait)
    vim.keymap.set("n", s.keys[name], function()
      owned()
      action(s, callback)
    end, { buffer = buf, silent = true, nowait = nowait, desc = "Glyph: " .. name:gsub("_", " ") })
  end
  local function is_longer(prefix, key)
    local code = vim.keycode(key)
    return #code > #prefix and vim.startswith(code, prefix)
  end
  local shortcuts = {}
  for name, callback in pairs(actions) do
    if s.keys[name] and not keymaps.menus[name] then
      -- A full chord already queued by Neovim may bypass the prefix.
      -- Claim it locally so e.g. a global cc cannot steal rapid input.
      if keymaps.via_menu(s.keys, name) then shortcuts[vim.keycode(s.keys[name])] = true end
      bind(name, callback, false)
    end
  end
  for name in pairs(keymaps.menus) do
    if s.keys[name] then
      local prefix = vim.keycode(s.keys[name])
      -- A global mapping (e.g. cc) must not delay a Glyph menu. Still honor
      -- any longer buffer-local mapping the user deliberately installed.
      local longer = vim.iter(api.nvim_buf_get_keymap(buf, "n")):any(function(map)
        return not shortcuts[vim.keycode(map.lhs)] and is_longer(prefix, map.lhs)
      end) or vim.iter(vim.tbl_keys(keymaps.menus)):any(function(other)
        return s.keys[other] and is_longer(prefix, s.keys[other])
      end)
      bind(name, actions[name], not longer)
    end
  end
  for name, reverse in pairs({ stage = false, unstage = true }) do
    if s.keys[name] then
      vim.keymap.set("x", s.keys[name], function()
        owned()
        local mode = vim.fn.mode()
        local a, b = vim.fn.line("v"), api.nvim_win_get_cursor(s.win)[1]
        vim.cmd.normal({ args = { "\027" }, bang = true })
        if mode ~= "v" and mode ~= "V" then
          vim.notify("Use characterwise or linewise Visual mode to select rows", vim.log.levels.WARN, { title = "glyph" })
          return
        end
        action(s, function() stage_selection(s, math.min(a, b), math.max(a, b), reverse) end)
      end, { buffer = buf, silent = true, desc = reverse and "Unstage selected diff rows" or "Stage selected diff rows" })
    end
  end
  help.sync(s)
end

local layout_group = api.nvim_create_augroup("GlyphHistoryLayout", { clear = true })
api.nvim_create_autocmd("WinClosed", {
  group = layout_group,
  callback = function(ev)
    local win = tonumber(ev.match)
    for buf, session in pairs(sessions) do
      if session.win == win then
        sessions[buf] = nil
        vim.schedule(function()
          help.hide(session)
          if api.nvim_buf_is_valid(buf) then api.nvim_buf_delete(buf, { force = true }) end
        end)
      end
    end
  end,
})
api.nvim_create_autocmd({ "WinResized", "VimResized", "BufWinEnter", "BufWinLeave", "WinEnter", "WinClosed" }, {
  group = layout_group,
  callback = function()
    vim.schedule(function()
      for _, session in pairs(sessions) do
        help.sync(session)
        reflow_history(session)
      end
    end)
  end,
})

function M.open()
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  if opening[win] then return end
  opening[win] = true
  vim.w[win].glyph_opening = true
  launch(function() open(win, buf) end, function()
    opening[win] = nil
    if api.nvim_win_is_valid(win) then vim.w[win].glyph_opening = false end
  end)
end

return M
