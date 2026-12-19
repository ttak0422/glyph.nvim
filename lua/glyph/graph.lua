local M = {}
local char = vim.fn.nr2char

function M.resolve_mode(opts)
  vim.validate("graph", opts, "table", true)
  local mode = opts and opts.mode
  if mode == nil then return "auto" end
  if mode ~= "auto" and mode ~= "kitty" and mode ~= "unicode" then
    error("Glyph graph.mode must be 'auto', 'kitty' or 'unicode'", 0)
  end
  return mode
end

local function use_kitty(mode)
  if mode ~= "auto" then return mode == "kitty" end
  local uis = vim.api.nvim_list_uis()
  if #uis ~= 1 or not uis[1].stdout_tty then return false end
  return vim.env.TERM == "xterm-kitty" or vim.env.TERM == "xterm-ghostty"
end

-- Kitty branch drawing characters (U+F5D0 onwards). Keep the double
-- horizontal stroke at independent crossings, which have no Kitty equivalent.
local strokes = {
  ["─"] = char(0xf5d0), ["│"] = char(0xf5d1), ["╎"] = char(0xf5d4),
  ["╭"] = char(0xf5d6), ["╮"] = char(0xf5d7), ["╰"] = char(0xf5d8), ["╯"] = char(0xf5d9),
}
local outgoing = { ["├"] = char(0xf5da), ["┤"] = char(0xf5dd) }
local incoming = { ["├"] = char(0xf5db), ["┤"] = char(0xf5de) }

local function connected(row, col)
  local cell = row and row.graph_cells and row.graph_cells[col]
  return cell and cell[1] ~= " "
end

local function node(rows, i, col, merge)
  local up, down = connected(rows[i - 1], col), connected(rows[i + 1], col)
  local solid = up and (down and 0xf5fa or 0xf5f8) or (down and 0xf5f6 or 0xf5ee)
  return char(merge and solid or solid + 1)
end

function M.render(rows, mode)
  local kitty = use_kitty(mode)
  local graphs, width, source = {}, 0, nil
  for i, row in ipairs(rows) do
    local graph, text = {}, {}
    for col, cell in ipairs(row.graph_cells or {}) do
      local symbol, color = cell[1], cell[2]
      local group
      if symbol == "*" or symbol == "◆" then
        -- All connector rows until the next commit originate at this lane.
        source = col
        group = symbol == "*" and "GlyphGraphNode" or "GlyphGraphMerge"
        if kitty then symbol = node(rows, i, col, symbol == "◆") end
      elseif color > 0 then
        group = "GlyphGraphLane" .. color
        if kitty then
          local junctions = col == source and outgoing or incoming
          symbol = junctions[symbol] or strokes[symbol] or symbol
        end
      end
      graph[col], text[col] = { symbol, group }, symbol
    end
    graphs[i] = graph
    local cells = vim.fn.strdisplaywidth(table.concat(text))
    -- A single double-width symbol would shift every lane to its right.
    if kitty and cells ~= #text then return M.render(rows, "unicode") end
    width = math.max(width, cells)
  end
  return graphs, width
end

return M
