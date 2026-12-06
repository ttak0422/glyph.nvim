local api = vim.api
local M = {}

local groups = {
  GlyphDiffAdd = "DiffAdd",
  GlyphDiffDelete = "DiffDelete",
  GlyphDiffHunk = "DiffChange",
  GlyphDiffFile = "Directory",
  GlyphDiffMeta = "Comment",
}

function M.highlights()
  for name, link in pairs(groups) do
    api.nvim_set_hl(0, name, { default = true, link = link })
  end
end

M.highlights()
api.nvim_create_autocmd("ColorScheme", {
  group = api.nvim_create_augroup("GlyphDiffHighlights", { clear = true }),
  callback = M.highlights,
})

local escapes = {
  a = "\a", b = "\b", t = "\t", n = "\n", v = "\v", f = "\f", r = "\r",
  ['"'] = '"', ["\\"] = "\\",
}

local function unquote(raw)
  raw = raw:gsub("\t$", "")
  if raw:sub(1, 1) ~= '"' then return raw end
  if raw:sub(-1) ~= '"' then return nil end
  local result, i = {}, 2
  while i < #raw do
    local ch = raw:sub(i, i)
    if ch == "\\" then
      local octal = raw:sub(i + 1, i + 3)
      if #octal == 3 and octal:match("^[0-3][0-7][0-7]$") then
        ch = string.char(tonumber(octal, 8))
        i = i + 3
      else
        i = i + 1
        ch = escapes[raw:sub(i, i)]
        if not ch then return nil end
      end
    end
    result[#result + 1] = ch
    i = i + 1
  end
  return table.concat(result)
end

local function unified_path(raw, prefix)
  local path = unquote(raw)
  if path and path:sub(1, 2) == prefix then return path:sub(3) end
end

function M.lines(text)
  local result, start, path, old_path, target
  result = {}
  local function finish(stop)
    if not start then return end
    for i = start, stop do
      result[i].path = path or old_path
    end
  end
  for i, line in ipairs(text) do
    local hl, number
    if line:match("^diff %-%-git ") then
      finish(i - 1)
      start, path, old_path, target = i, nil, nil, nil
      hl = "GlyphDiffFile"
    elseif start then
      local new_start = line:match("^@@ %-[0-9,]+ %+([0-9]+)[0-9,]* @@")
      if new_start then
        target = math.max(1, tonumber(new_start))
        hl, number = "GlyphDiffHunk", target
      elseif target then
        local prefix = line:sub(1, 1)
        number = target
        if prefix == "+" then
          hl, target = "GlyphDiffAdd", target + 1
        elseif prefix == "-" then
          hl = "GlyphDiffDelete"
        elseif prefix == " " then
          target = target + 1
        end
      elseif line:sub(1, 4) == "--- " then
        old_path, hl = unified_path(line:sub(5), "a/"), "GlyphDiffFile"
      elseif line:sub(1, 4) == "+++ " then
        path, hl = unified_path(line:sub(5), "b/"), "GlyphDiffFile"
      elseif line:match("^rename to ") or line:match("^copy to ") then
        path, hl = unquote(line:match("^[a-z]+ to (.+)$")), "GlyphDiffFile"
      elseif line ~= "" then
        hl = "GlyphDiffMeta"
      end
    end
    result[i] = { hl = hl, line = number }
  end
  finish(#text)
  return result
end

return M
