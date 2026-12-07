local backend = require("glyph.backend")
local git = require("glyph.git")
local M = {}

-- Compact relative ages approximate months as 30 days and years as 365 days.
local minute, hour, day = 60, 3600, 86400
local age_units = { { 365 * day, "y" }, { 30 * day, "M" }, { 7 * day, "w" },
  { day, "d" }, { hour, "h" }, { minute, "m" } }

function M.age(raw_timestamp, now)
  local timestamp = tonumber(raw_timestamp)
  if not timestamp then return "?" end
  local seconds = math.max(0, now - timestamp)
  for _, unit in ipairs(age_units) do
    if seconds >= unit[1] then return ("%d%s"):format(math.floor(seconds / unit[1]), unit[2]) end
  end
  return "0m"
end

local function format_row(row, indent, now, graph, graph_width)
  local text, marks = indent or "", {}
  local function append(value, group)
    if group and value ~= "" then
      local last = marks[#marks]
      if last and last.group == group and last.end_col == #text then
        last.end_col = #text + #value
      else
        marks[#marks + 1] = { col = #text, end_col = #text + #value, group = group }
      end
    end
    text = text .. value
  end
  if row.note then append(row.note, "GlyphHint") end
  for _, cell in ipairs(graph or {}) do
    local glyph, color = cell[1], cell[2]
    local group = glyph == "*" and "GlyphGraphNode" or glyph == "◆" and "GlyphGraphMerge"
      or color > 0 and ("GlyphGraphLane" .. color) or nil
    append(glyph, group)
  end
  if row.id then
    if graph_width then
      append(string.rep(" ", math.max(2, graph_width - vim.fn.strdisplaywidth(text) + 2)))
    end
    append(row.hash, "GlyphCommitHash")
    local refs = backend.decode(row, "refs")
    if refs and refs ~= "" then
      append("  ")
      append(git.visible(refs), "GlyphCommitRefs")
    end
    append("  ")
    append(git.visible(backend.decode(row, "subject")))
  end
  return {
    text = text, id = row.id, marks = marks,
    author = row.id and git.visible(backend.decode(row, "author")) or nil,
    age = row.id and M.age(row.date, now) or nil,
  }
end

local display = vim.fn.strdisplaywidth

local function fit(text, width)
  if width <= 0 then return "", 0 end
  if display(text) <= width then return text, #text end
  local ellipsis = "…"
  local available = width - display(ellipsis)
  if available < 0 then return "", 0 end
  local low, high = 0, vim.fn.strchars(text, true)
  while low < high do
    local next_char = math.floor((low + high + 1) / 2)
    if display(vim.fn.strcharpart(text, 0, next_char, true)) <= available then
      low = next_char
    else
      high = next_char - 1
    end
  end
  local kept = vim.fn.strcharpart(text, 0, low, true)
  return kept .. ellipsis, #kept
end

function M.layout(row, width, age_width)
  if not row.id then return row.text, row.marks end
  local author_width = math.min(15, math.max(0, width - age_width - 14))
  local author = fit(row.author, author_width)
  local visible_age = width >= age_width + 4 and row.age or ""
  local age_padding = visible_age ~= "" and age_width - display(visible_age) or 0
  local meta_width = (author ~= "" and display(author) + 1 or 0) + display(visible_age) + age_padding
  local left, bytes = fit(row.text, width - (meta_width > 0 and meta_width + 2 or 0))
  local marks = {}
  for _, mark in ipairs(row.marks) do
    if mark.col < bytes then
      marks[#marks + 1] = { col = mark.col, end_col = math.min(mark.end_col, bytes), group = mark.group }
    end
  end
  if meta_width == 0 then return left, marks end
  local text = left .. string.rep(" ", width - display(left) - meta_width)
  if author ~= "" then
    marks[#marks + 1] = { col = #text, end_col = #text + #author, group = "GlyphCommitAuthor" }
    text = text .. author .. " "
  end
  text = text .. string.rep(" ", age_padding)
  marks[#marks + 1] = { col = #text, end_col = #text + #visible_age, group = "GlyphCommitDate" }
  return text .. visible_age, marks
end

function M.recent(row, now)
  return format_row(row, "  ", now)
end

function M.rows(root, options)
  options = options or {}
  local rows = backend.await("read_graph", root, options.ref or "HEAD",
    vim.base64.encode(options.path or ""), options.limit or 100)
  local now, width, graphs, result = os.time(), 0, {}, {}
  for i, row in ipairs(rows) do
    local cells = row.graph_cells or {}
    graphs[i] = cells
    local text = table.concat(vim.tbl_map(function(cell) return cell[1] end, cells))
    width = math.max(width, display(text))
  end
  for i, row in ipairs(rows) do result[i] = format_row(row, nil, now, graphs[i], width) end
  return result
end

return M
