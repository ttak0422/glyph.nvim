local M = {}

local defaults = {
  help = "g?", open = "<CR>", toggle_diff = "<Tab>", diff = "d",
  stage = "s", unstage = "u", commit = "c", log_menu = "l", log = "ll", log_scope = "lo",
  stash = "z", branch = "b", fetch = "f", pull = "F", pull_upstream = "Fu", push = "P",
  pull_push_remote = "Fp", pull_elsewhere = "Fe", push_upstream = "Pu", push_push_remote = "Pp", push_elsewhere = "Pe",
  refresh = "g", close = "q", edit_commit = "cc", amend = "ca",
}

-- Each menu describes the suffix, the direct action and its label. The
-- help panel omits shortcuts already available through their parent prefix.
M.menus = {
  commit = { title = "Commit", { "c", "edit_commit", "Commit staged changes" }, { "a", "amend", "Amend last commit" } },
  log_menu = { title = "Log", { "l", "log", "Current branch log" }, { "o", "log_scope", "Choose log scope" } },
  pull = { title = "Pull (fast-forward only)",
    { "p", "pull_push_remote", "From push remote" }, { "u", "pull_upstream", "From upstream" },
    { "e", "pull_elsewhere", "From another remote branch" } },
  push = { title = "Push",
    { "p", "push_push_remote", "To push remote" }, { "u", "push_upstream", "To upstream" },
    { "e", "push_elsewhere", "To another remote branch" } },
}

-- True for a direct shortcut already represented by a menu suffix.
-- Such shortcuts need no separate help entry and must not delay the menu.
function M.via_menu(keys, action)
  if not keys[action] then return false end
  for name, menu in pairs(M.menus) do
    local prefix = keys[name]
    if prefix then
      for _, item in ipairs(menu) do
        if item[2] == action and vim.keycode(keys[action]) == vim.keycode(prefix .. item[1]) then
          return true
        end
      end
    end
  end
  return false
end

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
