local M = {}

local defaults = {
  help = "g?", open = "<CR>", toggle_diff = "<Tab>", diff = "d",
  stage = "s", unstage = "u", commit = "c", log = "l", log_scope = "L",
  stash = "Z", branch = "b", fetch = "f", pull = "p", push = "P",
  refresh = "R", close = "q", edit_commit = false, amend = false,
}

function M.resolve(opts)
  vim.validate("default_mappings", opts.default_mappings, "boolean", true)
  vim.validate("mappings", opts.mappings, "table", true)
  local keys, seen = {}, {}
  for action, key in pairs(opts.mappings or {}) do
    if defaults[action] == nil then error("Unknown Glyph mapping: " .. tostring(action), 0) end
    if key ~= false and (type(key) ~= "string" or key == "") then
      error("Glyph mapping " .. action .. " must be a key string or false", 0)
    end
  end
  for action, fallback in pairs(defaults) do
    local override = opts.mappings and opts.mappings[action]
    local key = override
    if key == nil then key = opts.default_mappings ~= false and fallback or false end
    keys[action] = key
    if key then
      local code = vim.keycode(key)
      if seen[code] then
        error(("Duplicate Glyph key %s for %s and %s"):format(key, seen[code], action), 0)
      end
      seen[code] = action
    end
  end
  return keys
end

return M
