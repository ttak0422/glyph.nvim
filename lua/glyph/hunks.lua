local M = {}

local function path_header(line, marker, prefix)
  if not line or not vim.startswith(line, marker) then return false end
  local path = line:sub(#marker + 1)
  return vim.startswith(path, prefix) or vim.startswith(path, '"' .. prefix)
end

function M.parse(lines, allow_new)
  local header, hunks, current = {}, {}
  for i, line in ipairs(lines) do
    if line:match("^@@ ") then
      current = { first = i, last = i, lines = {} }
      hunks[#hunks + 1] = current
    end
    if current then
      current.last = i
      current.lines[#current.lines + 1] = line
    else
      header[#header + 1] = line
    end
  end
  -- Renames, deletions, mode changes and binary patches are file-level actions.
  local regular = #header == 4
    and header[1]:match("^diff %-%-git ")
    and header[2]:match("^index .* 100[67][0-7][0-7]$")
    and path_header(header[3], "--- ", "a/")
    and path_header(header[4], "+++ ", "b/")
  local new_file = allow_new and #hunks == 1 and #header == 5
    and header[1]:match("^diff %-%-git ")
    and header[2]:match("^new file mode 100[67][0-7][0-7]$")
    and header[3]:match("^index 0+%.%.[0-9a-f]+$")
    and header[4] == "--- /dev/null"
    and path_header(header[5], "+++ ", "b/")
  return (regular or new_file) and hunks or {}, header
end

local function paired_start(start, from_count, to_count)
  if from_count == 0 then return start + 1 end
  if to_count == 0 then return start - 1 end
  return start
end

function M.whole(item, reverse)
  local hunk = vim.deepcopy(item.hunk.lines)
  local old_start, old_count, new_start, new_count, suffix =
    hunk[1]:match("^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@(.*)$")
  if not old_start then error("Unsupported diff hunk", 0) end
  old_start, old_count = tonumber(old_start), tonumber(old_count) or 1
  new_start, new_count = tonumber(new_start), tonumber(new_count) or 1
  -- Git apply locates the hunk using the postimage header (the other side
  -- after --reverse). Rebase that side onto the index when other hunks
  -- from the original patch are not being applied.
  if reverse then old_start = paired_start(new_start, new_count, old_count)
  else new_start = paired_start(old_start, old_count, new_count) end
  hunk[1] = ("@@ -%d,%d +%d,%d @@%s"):format(old_start, old_count, new_start, new_count, suffix)
  local zero_context = true
  for i = 2, #hunk do
    if hunk[i]:sub(1, 1) == " " then zero_context = false; break end
  end
  return table.concat(vim.list_extend(vim.deepcopy(item.header), hunk), "\n") .. "\n", zero_context, reverse
end

-- Build an index-side patch containing only selected changes. For unstage,
-- the index is the original diff's postimage, so read its range and invert signs.
function M.partial(item, first, last, reverse)
  local hunk = item.hunk.lines
  if item.section == "untracked" then
    local body = {}
    for i = 2, #hunk do
      if i >= first and i <= last and hunk[i]:sub(1, 1) == "+" then
        body[#body + 1] = hunk[i]
        if hunk[i + 1] and hunk[i + 1]:sub(1, 1) == "\\" then
          body[#body + 1] = hunk[i + 1]
        end
      end
    end
    if #body == 0 then error("Select at least one added line", 0) end
    local count = #body - (body[#body]:sub(1, 1) == "\\" and 1 or 0)
    local header = item.header
    -- The full-file index hash is not the hash of this selected subset.
    local patch = { header[1], header[2], header[4], header[5], ("@@ -0,0 +1,%d @@"):format(count) }
    return table.concat(vim.list_extend(patch, body), "\n") .. "\n", true, false
  end
  if reverse and item.header[4] == "--- /dev/null" then
    local body, old_count, new_count = {}, 0, 0
    for i = 2, #hunk do
      local line = hunk[i]
      if line:sub(1, 1) == "+" then
        old_count = old_count + 1
        if i >= first and i <= last then
          body[#body + 1] = "-" .. line:sub(2)
        else
          body[#body + 1] = " " .. line:sub(2)
          new_count = new_count + 1
        end
      elseif line:sub(1, 1) == "\\" then
        body[#body + 1] = line
      else
        error("Unsupported new file diff", 0)
      end
    end
    if old_count == new_count then error("Select at least one added line", 0) end
    local header = item.header
    if new_count == 0 then
      return M.whole(item, true)
    end
    local from = header[5]:gsub('^%+%+%+ ("?)b/', '--- %1a/')
    local patch = { header[1], from, header[5], ("@@ -1,%d +1,%d @@"):format(old_count, new_count) }
    return table.concat(vim.list_extend(patch, body), "\n") .. "\n", false, false
  end
  local old_start = tonumber(hunk[1]:match(reverse and "^@@ %-[%d,]+ %+(%d+)" or "^@@ %-(%d+)"))
  if not old_start then error("Unsupported diff hunk", 0) end
  local selected, changes, has_eof, context = 0, 0, false, 0
  local old_count, new_count, body = 0, 0, {}
  for i = 2, #hunk do
    local line = hunk[i]
    local kind = line:sub(1, 1)
    if reverse then
      if kind == "+" then kind = "-" elseif kind == "-" then kind = "+" end
    end
    local keep = i >= first and i <= last
    if kind == "+" or kind == "-" then
      changes = changes + 1
      if keep then selected = selected + 1 end
    end
    if kind == " " or (kind == "-" and not keep) then context = context + 1 end
    if kind == " " or kind == "-" then old_count = old_count + 1 end
    if kind == " " or (kind == "+" and keep) or (kind == "-" and not keep) then new_count = new_count + 1 end
    if kind == " " or ((kind == "+" or kind == "-") and keep) then
      body[#body + 1] = kind .. line:sub(2)
    elseif kind == "-" then
      body[#body + 1] = " " .. line:sub(2)
    elseif kind == "\\" then
      has_eof = true
    elseif kind ~= "+" then
      error("Unsupported diff line", 0)
    end
  end
  if selected == 0 then error("Select at least one added or removed line", 0) end
  if selected == changes then
    return M.whole(item, reverse)
  end
  if has_eof then error("Use the whole-hunk action when its final line has no newline", 0) end
  local new_start = paired_start(old_start, old_count, new_count)
  local patch = { item.header[1], item.header[3], item.header[4] }
  patch[#patch + 1] = ("@@ -%d,%d +%d,%d @@"):format(old_start, old_count, new_start, new_count)
  return table.concat(vim.list_extend(patch, body), "\n") .. "\n", context == 0
end

return M
