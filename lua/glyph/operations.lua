local backend = require("glyph.backend")
local git = require("glyph.git")
local M = {}

local function choose(prompt, items)
  return backend.ui(function(done)
    vim.ui.select(items, { prompt = prompt, format_item = function(item) return item.label end }, done)
  end)
end

local function input(prompt)
  return backend.ui(function(done) vim.ui.input({ prompt = prompt }, done) end)
end

local function split(value)
  if value == "" then return {} end
  return vim.split(value:gsub("\n$", ""), "\n", { plain = true })
end

local function config(root, key, kind)
  local args = { "config" }
  if kind then args[#args + 1] = "--type=" .. kind end
  vim.list_extend(args, { "--null", "--get-all", key })
  local result = git.run(root, args)
  if result.code == 1 and result.stderr == "" then return {} end
  if result.code ~= 0 then error(vim.trim(result.stderr), 0) end
  if result.stdout == "" then return {} end
  return vim.split(result.stdout:sub(1, -2), "\0", { plain = true })
end

local function last(values)
  return values[#values]
end

local function head(root)
  local branch = git.run(root, { "symbolic-ref", "-q", "HEAD" })
  if branch.code ~= 0 and branch.code ~= 1 then error(vim.trim(branch.stderr), 0) end
  local ref = branch.code == 0 and vim.trim(branch.stdout) or nil
  local rev = git.run(root, { "rev-parse", "--verify", "--quiet", "HEAD" })
  if rev.code ~= 0 and rev.code ~= 1 then error(vim.trim(rev.stderr), 0) end
  return { ref = ref, name = ref and ref:match("^refs/heads/(.+)$"), id = rev.code == 0 and vim.trim(rev.stdout) or nil }
end

local function require_current(root, original, visible)
  if not visible() then return false end
  if not vim.deep_equal(original, head(root)) then error("HEAD changed; reopen the operation", 0) end
  return visible()
end

local function remotes(root)
  return split(git.output(root, { "remote" }))
end

local function upstream(root, name)
  local remote = last(config(root, "branch." .. name .. ".remote"))
  local refs = config(root, "branch." .. name .. ".merge")
  if remote and #refs == 1 and refs[1]:match("^refs/heads/.+") then
    return { remote = remote, ref = refs[1] }
  end
end

local function push_remote(root, name)
  return last(config(root, "branch." .. name .. ".pushRemote")) or last(config(root, "remote.pushDefault"))
end

local function remote_signature(root, name, push)
  if not vim.tbl_contains(remotes(root), name) then
    error("Not a configured Git remote: " .. git.visible(name), 0)
  end
  local args = push and { "remote", "get-url", "--push", "--all", "--", name }
    or { "remote", "get-url", "--all", "--", name }
  local urls = git.output(root, args)
  if push and (#split(urls) ~= 1 or last(config(root, "remote." .. name .. ".mirror", "bool")) == "true") then
    error("Single-branch push requires one push URL and a non-mirror remote", 0)
  end
  return urls
end

local function label(remote, ref)
  return git.visible(remote .. "/" .. ref:gsub("^refs/heads/", ""))
end

-- Return a command plan only after the user has selected the mutation.
function M.branch(root, visible)
  local original = head(root)
  local items = { { label = "Create and switch to a new branch", create = true } }
  local refs = split(git.output(root, {
    "for-each-ref", "--format=%(refname)%00%(symref)", "refs/heads", "refs/remotes",
  }))
  for _, record in ipairs(refs) do
    local ref, symref = record:match("^([^%z]+)%z(.*)$")
    if ref and symref == "" and ref ~= original.ref then
      local name = ref:match("^refs/heads/(.+)$")
      items[#items + 1] = {
        label = name and ("Switch to " .. git.visible(name)) or ("Track " .. git.visible(ref:sub(14))),
        args = name and { "switch", "--no-guess", "--", name } or { "switch", "--track", "--", ref },
      }
    end
  end
  if not visible() then return end
  local selected = choose("Branch", items)
  if not selected or not visible() then return end
  local args = selected.args
  if selected.create then
    local name = input("New branch name: ")
    if not name or name == "" or not visible() then return end
    -- Check the literal ref name rather than allowing @{-1} expansion via --branch.
    git.output(root, { "check-ref-format", "refs/heads/" .. name })
    if name:sub(1, 1) == "-" then error("Branch names cannot start with '-'", 0) end
    args = { "switch", "--create", name }
  end
  if require_current(root, original, visible) then return args, "Branch updated" end
end

function M.fetch(root, visible)
  local items = {}
  for _, name in ipairs(remotes(root)) do
    items[#items + 1] = { remote = name, label = git.visible(name), signature = remote_signature(root, name, false) }
  end
  if #items == 0 then error("No Git remotes configured", 0) end
  if not visible() then return end
  local selected = choose("Fetch from", items)
  if not selected or not visible() then return end
  if remote_signature(root, selected.remote, false) ~= selected.signature then
    error("Fetch destination changed; reopen the menu", 0)
  end
  if visible() then return { "fetch", "--", selected.remote }, "Fetched " .. selected.label end
end

function M.pull(root, visible)
  local original = head(root)
  local target = original.name and upstream(root, original.name)
  if not target or not vim.tbl_contains(remotes(root), target.remote) then
    error("Pull requires a branch with one configured remote upstream", 0)
  end
  target.label = label(target.remote, target.ref)
  local signature = remote_signature(root, target.remote, false)
  if not visible() then return end
  if not choose("Pull (fast-forward only)", { target }) then return end
  if not require_current(root, original, visible) then return end
  local current = upstream(root, original.name)
  if not current or current.remote ~= target.remote or current.ref ~= target.ref
      or remote_signature(root, target.remote, false) ~= signature then
    error("Pull upstream changed; reopen the menu", 0)
  end
  if visible() then
    return { "pull", "--no-rebase", "--ff-only", "--", target.remote, target.ref }, "Pulled " .. target.label
  end
end

function M.push(root, visible)
  local original = head(root)
  if not original.name or not original.id then error("Push requires a checked-out branch with a commit", 0) end
  local names = remotes(root)
  if #names == 0 then error("No Git remotes configured", 0) end
  local items, configured = {}, push_remote(root, original.name)
  local function add(remote, ref, action)
    local ok, signature = pcall(remote_signature, root, remote, true)
    if ok then
      items[#items + 1] = {
        remote = remote, ref = ref, action = action, signature = signature,
        label = action .. ": " .. label(remote, ref),
      }
    else
      items[#items + 1] = { label = action .. ": " .. label(remote, ref) .. " (unavailable)", error = signature }
    end
  end
  if configured then
    add(configured, original.ref, "Publish")
  else
    for _, name in ipairs(names) do add(name, original.ref, "Publish") end
  end
  local tracked = upstream(root, original.name)
  if tracked and vim.tbl_contains(names, tracked.remote) then add(tracked.remote, tracked.ref, "Upstream") end
  if not visible() then return end
  local target = choose("Push current branch to", items)
  if not target or not require_current(root, original, visible) then return end
  if target.error then error(target.error, 0) end
  if remote_signature(root, target.remote, true) ~= target.signature then
    error("Push destination changed; reopen the menu", 0)
  end
  if target.action == "Upstream" then
    local current = upstream(root, original.name)
    if not current or current.remote ~= target.remote or current.ref ~= target.ref then
      error("Push upstream changed; reopen the menu", 0)
    end
  elseif push_remote(root, original.name) ~= configured then
    error("Push remote changed; reopen the menu", 0)
  end
  if visible() then
    return { "push", "--no-follow-tags", "--recurse-submodules=no", "--", target.remote,
      original.id .. ":" .. target.ref }, "Pushed to " .. label(target.remote, target.ref)
  end
end

function M.commit_mode()
  local selected = choose("Commit", { { label = "Commit staged changes" }, { label = "Amend last commit", amend = true } })
  return selected
end

return M
