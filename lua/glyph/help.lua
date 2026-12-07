local api = vim.api
local M = {}
local panels = {}
local keymaps = require("glyph.keymaps")
local menus = keymaps.menus

local function entries(session)
  local items, keys = {}, session.keys
  local function add(action, label, prefix)
    if keys[action] then items[#items + 1] = { (prefix or "") .. keys[action], label } end
  end
  local function menu(action)
    local definition = menus[action]
    add(action, definition.title .. " menu")
    for _, item in ipairs(definition) do
      local _, direct, label = unpack(item)
      if not keymaps.via_menu(keys, direct) then add(direct, label) end
    end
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
    menu("commit")
    menu("log_menu")
    add("stash", "Stash")
    add("branch", "Branch")
    add("fetch", "Fetch")
    menu("pull")
    add("push", "Push")
  elseif session.page == "log" then
    add("open", "Open commit details")
    menu("log_menu")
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

local ns = api.nvim_create_namespace("glyph-help")

local function visible(session)
  return api.nvim_win_is_valid(session.win) and api.nvim_win_get_buf(session.win) == session.buf
end

local function live(state)
  return state and api.nvim_win_is_valid(state.win) and api.nvim_win_get_buf(state.win) == state.buf
end

local function paint(session, state)
  local width = api.nvim_win_get_width(session.win)
  local total = api.nvim_win_get_height(session.win) + api.nvim_win_get_height(state.win)
  local layout = table.concat({ session.page, state.menu or "help", width, total }, ":")
  if layout == state.layout then return end
  state.layout = layout
  local items = entries(session)
  if state.menu then
    items = {}
    for _, item in ipairs(menus[state.menu]) do items[#items + 1] = { item[1], item[3] } end
  end
  local width_of = vim.fn.strdisplaywidth
  local widest, key_width, lines = 0, 4, {}
  for _, item in ipairs(items) do key_width = math.max(key_width, width_of(item[1])) end
  for i, item in ipairs(items) do
    lines[i] = "  " .. item[1] .. string.rep(" ", key_width - width_of(item[1]) + 1) .. item[2]
    widest = math.max(widest, width_of(lines[i]))
  end
  local column = widest + 3
  local cols = math.max(1, math.min(3, math.floor((width + 3) / column)))
  local rows = math.ceil(#items / cols)
  local heading = state.menu and ("  Glyph " .. menus[state.menu].title) or "  Glyph Help"
  local output, marks = { heading }, {}
  for row = 1, rows do
    local line = ""
    for col = 0, cols - 1 do
      local i = row + col * rows
      if lines[i] then
        local left = #line
        marks[#marks + 1] = { row, left + 2, left + 2 + #items[i][1] }
        line = line .. lines[i]
        if lines[i + rows] then line = line .. string.rep(" ", column - width_of(lines[i])) end
      end
    end
    output[row + 1] = line
  end
  if state.actions then output[#output + 1] = "  Esc  Back to help" end
  vim.bo[state.buf].modifiable = true
  api.nvim_buf_set_lines(state.buf, 0, -1, false, output)
  vim.bo[state.buf].modified, vim.bo[state.buf].modifiable = false, false
  api.nvim_buf_clear_namespace(state.buf, ns, 0, -1)
  api.nvim_buf_set_extmark(state.buf, ns, 0, 2, { end_col = #heading, hl_group = "Title" })
  for _, mark in ipairs(marks) do
    api.nvim_buf_set_extmark(state.buf, ns, mark[1], mark[2], { end_col = mark[3], hl_group = "Identifier" })
  end
  -- Leave most of a short window for status/diff. g? lets the user scroll the panel.
  local height = math.min(#output, math.max(1, math.floor(total / 3)))
  if api.nvim_win_get_height(state.win) ~= height then pcall(api.nvim_win_set_height, state.win, height) end
end

function M.hide(session)
  local state = panels[session.win]
  if not state or state.session ~= session then return end
  panels[session.win] = nil
  if not live(state) then return end
  for _, other in ipairs(api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(state.win))) do
    if other ~= state.win and api.nvim_win_get_config(other).relative == "" then
      api.nvim_win_close(state.win, true)
      return
    end
  end
  -- If the owner was the only other split, keep the editor open without the panel.
  for key, value in pairs(state.original) do vim.wo[state.win][key] = value end
  local fallback = session.previous
  if not api.nvim_buf_is_valid(fallback) then fallback = api.nvim_create_buf(true, false) end
  api.nvim_win_set_buf(state.win, fallback)
end

function M.sync(session)
  if not visible(session) then M.hide(session); return end
  local state = panels[session.win]
  if not live(state) then
    if api.nvim_win_get_tabpage(session.win) ~= api.nvim_get_current_tabpage() then return end
    if api.nvim_win_get_height(session.win) < 4 or api.nvim_win_get_width(session.win) < 12 then return end
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden, vim.bo[buf].filetype = "wipe", "glyph-help"
    local ok, win = pcall(api.nvim_open_win, buf, false, { win = session.win, split = "below", height = 1 })
    if not ok then api.nvim_buf_delete(buf, { force = true }); return end
    state = { win = win, buf = buf, session = session, original = {} }
    panels[session.win] = state
    local opts = vim.wo[win]
    for key, value in pairs({
      wrap = true, winfixheight = true, number = false, relativenumber = false, cursorline = false,
      list = false, foldenable = false, foldcolumn = "0", signcolumn = "no", winbar = "", statuscolumn = "",
    }) do
      state.original[key], opts[key] = opts[key], value
    end
    local function back()
      if not visible(session) then M.hide(session); return end
      state.actions, state.menu = nil, nil
      api.nvim_set_current_win(session.win)
      if state.saved then vim.fn.winrestview(state.saved); state.saved = nil end
      M.sync(session)
    end
    local panel_keys = { ["<Esc>"] = true }
    for _, key in pairs({ session.keys.help, session.keys.close }) do
      if key then panel_keys[key] = true end
    end
    local suffixes = {}
    for _, definition in pairs(menus) do
      for _, item in ipairs(definition) do suffixes[item[1]] = true end
    end
    for key in pairs(vim.tbl_extend("force", suffixes, panel_keys)) do
      vim.keymap.set("n", key, function()
        local callback = state.actions and state.actions[key]
        if callback or panel_keys[key] then back() end
        if callback then callback() end
      end, { buffer = buf, silent = true })
    end
  elseif api.nvim_get_current_win() ~= state.win and state.actions then
    state.actions, state.menu, state.saved = nil, nil, nil
  end
  paint(session, state)
  return state
end

local function focus(session, menu, actions)
  local state = M.sync(session)
  if not state then error("Window is too small to show the Glyph panel", 0) end
  state.saved = api.nvim_win_call(session.win, vim.fn.winsaveview)
  state.menu, state.actions = menu, actions
  paint(session, state)
  api.nvim_set_current_win(state.win)
  api.nvim_win_set_cursor(state.win, { 1, 0 })
end

function M.open(session)
  focus(session)
end

function M.menu(session, name, dispatch)
  local actions = {}
  for _, item in ipairs(menus[name]) do
    actions[item[1]] = function() dispatch(item[2]) end
  end
  focus(session, name, actions)
end

return M
