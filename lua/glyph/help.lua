local api = vim.api
local M = {}

local function entries(session)
  local items, keys = {}, session.keys
  local function add(action, label, prefix)
    if keys[action] then items[#items + 1] = { (prefix or "") .. keys[action], label } end
  end
  local function stage(label)
    add("stage", "Stage" .. label)
    add("unstage", "Unstage" .. label)
  end
  if session.page == "status" then
    add("toggle_diff", "Toggle inline diff")
    add("open", "Open file / commit")
    stage(" section / file / hunk")
    add("stage", "Stage selected rows", "V + ")
    add("unstage", "Unstage selected rows", "V + ")
    add("diff", "Open dedicated diff")
    add("commit", "Commit / amend")
    add("edit_commit", "New commit")
    add("amend", "Amend commit")
    add("log", "Open log")
    add("log_scope", "Choose log scope")
    add("stash", "Stash")
    add("branch", "Branch")
    add("fetch", "Fetch")
    add("pull", "Pull (fast-forward)")
    add("push", "Push")
  elseif session.page == "log" then
    add("open", "Open commit details")
    add("log_scope", "Choose log scope")
  else
    add("open", "Open working-tree file")
    if not session.detail.id then
      local section = session.detail.section
      if section == "worktree" or section == "untracked" then
        add("stage", "Stage hunk")
        add("stage", "Stage selected rows", "V + ")
      elseif section == "staged" then
        add("unstage", "Unstage hunk")
        add("unstage", "Unstage selected rows", "V + ")
      end
    end
  end
  add("refresh", "Refresh")
  add("close", session.page == "status" and "Close Glyph" or "Back")
  return items
end

function M.open(session)
  local items = entries(session)
  local width, height = api.nvim_win_get_width(session.win), api.nvim_win_get_height(session.win)
  if width < 12 or height < 3 then error("Window is too small to show Glyph help", 0) end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "glyph-help"
  local lines = {}
  local widest, key_width = 0, 7
  local width_of = vim.fn.strdisplaywidth
  for _, item in ipairs(items) do key_width = math.max(key_width, width_of(item[1])) end
  for i, item in ipairs(items) do
    lines[i] = "  " .. item[1] .. string.rep(" ", key_width - width_of(item[1]) + 1) .. item[2]
    widest = math.max(widest, width_of(lines[i]))
  end
  local column = widest + 4
  local cols = width - 2 >= column + widest and 2 or 1
  local output, marks = {}, {}
  local rows = math.ceil(#items / cols)
  for i = 1, rows do
    local line = lines[i]
    marks[#marks + 1] = { i - 1, 2, #items[i][1] + 2 }
    if cols == 2 and lines[i + rows] then
      local next_col = #line + column - width_of(line)
      line = line .. string.rep(" ", column - width_of(line)) .. lines[i + rows]
      marks[#marks + 1] = { i - 1, next_col + 2, next_col + #items[i + rows][1] + 2 }
    end
    output[i] = line
  end
  output[#output + 1] = ""
  local dismiss, seen = {}, {}
  for _, key in ipairs({ session.keys.help, session.keys.close, "<Esc>" }) do
    if key and not seen[key] then
      dismiss[#dismiss + 1] = key
      seen[key] = true
    end
  end
  output[#output + 1] = "  " .. table.concat(dismiss, " / ") .. "  Dismiss help"
  api.nvim_buf_set_lines(buf, 0, -1, false, output)
  local ns = api.nvim_create_namespace("glyph-help")
  for _, mark in ipairs(marks) do
    api.nvim_buf_set_extmark(buf, ns, mark[1], mark[2], { end_col = mark[3], hl_group = "Identifier" })
  end
  vim.bo[buf].modifiable = false
  local ok, win = pcall(api.nvim_open_win, buf, true, {
    relative = "win", win = session.win, anchor = "SW", row = height, col = 0,
    width = math.min(width - 2, cols == 2 and column + widest + 2 or math.max(widest + 2, 32)),
    height = math.max(1, math.min(#output, height - 2)), style = "minimal", border = "rounded",
    title = " Glyph Help ", title_pos = "left",
  })
  if not ok then api.nvim_buf_delete(buf, { force = true }); error(win, 0) end
  vim.wo[win].wrap = true
  local function close()
    if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
  end
  for _, key in ipairs(dismiss) do vim.keymap.set("n", key, close, { buffer = buf, silent = true }) end
  local events = api.nvim_create_augroup("GlyphHelp" .. buf, { clear = true })
  api.nvim_create_autocmd("WinClosed", {
    group = events, pattern = tostring(session.win), once = true, callback = close,
  })
  api.nvim_create_autocmd("BufWipeout", {
    group = events, buffer = session.buf, once = true, callback = close,
  })
  api.nvim_create_autocmd("BufWipeout", {
    group = events, buffer = buf, once = true, callback = function() api.nvim_del_augroup_by_id(events) end,
  })
end

return M
