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

local function configured_target(root, original, destination)
  if destination == "upstream" then
    return upstream(root, original.name)
  elseif destination == "push_remote" then
    local remote = push_remote(root, original.name)
    if remote then return { remote = remote, ref = original.ref } end
  end
end

local function transfer(root, visible, direction, destination)
  local original = head(root)
  local pushing = direction == "push"
  if not original.name or not original.id then
    error((pushing and "Push" or "Pull") .. " requires a checked-out branch with a commit", 0)
  end

  local target, signature
  if destination == "elsewhere" then
    local remote = input("Remote name: ")
    if not remote or remote == "" or not require_current(root, original, visible) then return end
    signature = remote_signature(root, remote, pushing)
    local branch = input("Remote branch name (blank for " .. git.visible(original.name) .. "): ")
    if branch == nil or not visible() then return end
    local ref = branch == "" and original.ref or ("refs/heads/" .. branch)
    git.output(root, { "check-ref-format", ref })
    target = { remote = remote, ref = ref }
  else
    target = configured_target(root, original, destination)
    if not target then
      error(destination == "upstream" and "No single configured upstream branch"
        or "No push remote configured; set branch.pushRemote or remote.pushDefault", 0)
    end
    signature = remote_signature(root, target.remote, pushing)
  end

  if not require_current(root, original, visible) then return end
  if (destination ~= "elsewhere" and not vim.deep_equal(configured_target(root, original, destination), target))
    or remote_signature(root, target.remote, pushing) ~= signature then
    error("Remote destination changed; reopen the menu", 0)
  end
  if not visible() then return end
  local target_label = label(target.remote, target.ref)
  if pushing then
    return { "push", "--no-follow-tags", "--recurse-submodules=no", "--", target.remote,
      original.id .. ":" .. target.ref }, "Pushed to " .. target_label
  end
  return { "pull", "--no-rebase", "--ff-only", "--", target.remote, target.ref }, "Pulled " .. target_label
end

function M.pull(root, visible, destination)
  return transfer(root, visible, "pull", destination)
end

function M.push(root, visible, destination)
  return transfer(root, visible, "push", destination)
end

return M
