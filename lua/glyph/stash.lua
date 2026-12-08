local backend = require("glyph.backend")
local git = require("glyph.git")
local M = {}

local function select_item(prompt, items)
  return backend.ui(function(done)
    vim.ui.select(items, { prompt = prompt, format_item = function(item) return item.label end }, done)
  end)
end

local function list(root)
  local output = git.output(root, { "stash", "list", "-z", "--format=%gd%x00%H%x00%gs" })
  if output == "" then return {}, output end
  local fields = vim.split(output, "\0", { plain = true })
  if fields[#fields] ~= "" or (#fields - 1) % 3 ~= 0 then
    error("Unexpected Git stash list format", 0)
  end
  local entries = {}
  for i = 1, #fields - 1, 3 do
    local ref, oid, message = fields[i], fields[i + 1], fields[i + 2]
    if not ref:match("^stash@{%d+}$") or not oid:match("^%x+$") or (#oid ~= 40 and #oid ~= 64) then
      error("Unexpected Git stash reference", 0)
    end
    entries[#entries + 1] = {
      ref = ref, oid = oid, message = message,
      label = ref .. "  " .. git.visible(message),
    }
  end
  return entries, output
end

local function head(root)
  local branch = git.run(root, { "symbolic-ref", "-q", "HEAD" })
  if branch.code ~= 0 and branch.code ~= 1 then error(vim.trim(branch.stderr), 0) end
  local id = git.run(root, { "rev-parse", "-q", "--verify", "HEAD" })
  if id.code ~= 0 and id.code ~= 1 then error(vim.trim(id.stderr), 0) end
  return { branch = vim.trim(branch.stdout), id = vim.trim(id.stdout) }
end

local function same_head(root, original, visible)
  if not visible() then return false end
  if not vim.deep_equal(head(root), original) then error("HEAD changed; reopen the stash menu", 0) end
  return visible()
end

local function run(root, args, success)
  local result = git.run(root, args)
  if result.code ~= 0 then
    local failure = vim.trim((result.stdout or "") .. "\n" .. (result.stderr or ""))
    error(failure ~= "" and failure or ("Git stash failed with status " .. result.code), 0)
  end
  if success then
    vim.notify(success, vim.log.levels.INFO, { title = "glyph" })
  elseif success ~= false then
    local message = vim.trim(result.stdout or "")
    if message ~= "" then vim.notify(message, vim.log.levels.INFO, { title = "glyph" }) end
  end
  return true
end

function M.open(root, visible)
  local original = head(root)
  local entries, snapshot = list(root)
  local items = {
    { label = "Save tracked changes…", save = true },
    { label = "Save including untracked files…", save = true, untracked = true },
  }
  vim.list_extend(items, entries)
  if not visible() then return end
  local selected = select_item(("Stash (%d saved)"):format(#entries), items)
  if not selected or not visible() then return end

  if selected.save then
    if original.id == "" then error("Create an initial commit before stashing changes", 0) end
    local message = backend.ui(function(done)
      vim.ui.input({ prompt = "Stash message (optional): " }, done)
    end)
    if message == nil or not same_head(root, original, visible) then return end
    if message:find("\0", 1, true) then error("Stash message cannot contain a NUL byte", 0) end
    local args = { "stash", "push" }
    if selected.untracked then args[#args + 1] = "--include-untracked" end
    if vim.trim(message) ~= "" then vim.list_extend(args, { "-m", message }) end
    return run(root, args)
  end

  local action = select_item(selected.label, {
    { label = "Apply (keep stash)", verb = "apply" },
    { label = "Pop (remove on success)", verb = "pop" },
  })
  if not action or not same_head(root, original, visible) then return end
  if action.verb == "apply" then
    -- An immutable object ID cannot select a different stash if the reflog moves.
    return run(root, { "stash", "apply", "--index", "--", selected.oid }, "Applied " .. selected.ref)
  end

  -- Keep revalidation, apply, and removal in one backend operation. All
  -- linked worktrees share the same stash stack, even in different editors.
  local result = backend.await("stash_pop", root, selected.ref, selected.oid, vim.base64.encode(snapshot))
  vim.notify(result ~= "" and result or ("Popped " .. selected.ref),
    result ~= "" and vim.log.levels.WARN or vim.log.levels.INFO, { title = "glyph" })
  return true
end

return M
