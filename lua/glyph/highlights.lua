local api = vim.api
local M, applied = {}, {}

-- Magit colors Git's graph lanes by ANSI role, not by diagnostic meaning.
-- Choose readable equivalents for each background, independent of syntax colors.
local palette = {
  dark = { "#f27783", "#83d49b", "#eac56a", "#82aaff", "#cf9eea", "#6ed6db" },
  light = { "#a8213e", "#1d693b", "#795600", "#294eaa", "#833e96", "#006875" },
}

local function luminance(rgb)
  local function linear(c)
    c = c / 255
    return c <= 0.04045 and c / 12.92 or ((c + 0.055) / 1.055) ^ 2.4
  end
  return 0.2126 * linear(math.floor(rgb / 65536)) + 0.7152 * linear(math.floor(rgb / 256) % 256)
    + 0.0722 * linear(rgb % 256)
end

local function graph_default(name, opts)
  local current = api.nvim_get_hl(0, { name = name, create = false })
  local own = applied[name]
  if next(current) ~= nil and not vim.deep_equal(current, own) then return end
  api.nvim_set_hl(0, name, opts)
  applied[name] = api.nvim_get_hl(0, { name = name, create = false })
end

function M.graph()
  local bg = api.nvim_get_hl(0, { name = "Normal", link = false, create = false }).bg
  local light = (bg and luminance(bg) > 0.179) or (not bg and vim.o.background == "light")
  local colors = palette[light and "light" or "dark"]
  for i, fg in ipairs(colors) do
    graph_default("GlyphGraphLane" .. i, { fg = fg, ctermfg = i + (light and 0 or 8) })
  end
  local node = light and "#455669" or "#cbd5e1"
  graph_default("GlyphGraphNode", { fg = node, ctermfg = light and 8 or 7 })
  graph_default("GlyphGraphMerge", { fg = node, ctermfg = light and 8 or 7, bold = true })
end

function M.apply()
  for name, link in pairs({
    GlyphTitle = "Title", GlyphHeading = "Title", GlyphBranch = "Identifier",
    GlyphHint = "Comment", GlyphConflict = "DiagnosticError",
    GlyphUntracked = "DiagnosticWarn", GlyphUnstaged = "DiagnosticInfo",
    GlyphStaged = "DiagnosticOk", GlyphCommitHash = "Special",
    GlyphCommitDate = "Number", GlyphCommitAuthor = "Type", GlyphCommitRefs = "DiagnosticOk",
  }) do
    api.nvim_set_hl(0, name, { default = true, link = link })
  end
  M.graph()
end

local group = api.nvim_create_augroup("GlyphHighlights", { clear = true })
api.nvim_create_autocmd("ColorScheme", { group = group, callback = M.apply })
api.nvim_create_autocmd("OptionSet", { group = group, pattern = "background", callback = M.graph })

return M
