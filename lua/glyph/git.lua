local M = {}
local backend = require("glyph.backend")
local function environment(extra)
  local env = vim.fn.environ()
  -- An editor spawned by a Git hook may have inherited another worktree's scope.
  for _, key in ipairs({
    "GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_PREFIX",
    "GIT_NAMESPACE", "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES",
    "GIT_QUARANTINE_PATH", "GIT_SHALLOW_FILE",
    "GIT_LITERAL_PATHSPECS", "GIT_GLOB_PATHSPECS", "GIT_NOGLOB_PATHSPECS", "GIT_ICASE_PATHSPECS",
  }) do
    env[key] = nil
  end
  return vim.tbl_extend("force", env, extra)
end

local path_commands = { add = true, diff = true, reset = true, rm = true, show = true }
local function argv(args)
  local command = { "git", "--no-pager" }
  if path_commands[args[1]] then
    for i = 2, #args - 1 do
      if args[i] == "--" then
        command[#command + 1] = "--literal-pathspecs"
        break
      end
    end
  end
  return vim.list_extend(command, args)
end

function M.run(root, args, stdin)
  if backend.in_task() then
    local network = args[1] == "fetch" or args[1] == "pull" or args[1] == "push"
    local result = backend.await(network and "exec_remote" or "exec", root, vim.tbl_map(vim.base64.encode, args), vim.base64.encode(stdin or ""))
    backend.decode(result, "stdout")
    backend.decode(result, "stderr")
    return result
  end
  -- Git's waiting editor still uses the native pre-submit check.
  return vim.system(argv(args), { cwd = root, stdin = stdin, clear_env = true, env = environment({ GIT_OPTIONAL_LOCKS = "0" }) }):wait(8000)
end

function M.output(root, args, stdin, allow_difference)
  local result = M.run(root, args, stdin)
  if result.code ~= 0 and not (allow_difference and result.code == 1) then
    error(vim.trim(result.stderr or "") ~= "" and vim.trim(result.stderr) or ("git exited " .. result.code), 0)
  end
  return result.stdout
end

function M.root(cwd)
  return M.output(cwd, { "rev-parse", "--show-toplevel" }):gsub("\n$", "")
end

function M.visible(path)
  return (path:gsub("[%z\1-\31\127]", function(c)
    if c == "\n" then return "\\n" end
    if c == "\t" then return "\\t" end
    return ("\\x%02x"):format(c:byte())
  end))
end

function M.status(root, recent)
  local result = backend.await("read_status", root, recent == true)
  backend.decode(result, "branch")
  for _, section in ipairs({ "untracked", "worktree", "staged", "conflicts" }) do
    for _, entry in ipairs(result[section]) do
      backend.decode(entry, "path")
      backend.decode(entry, "old")
    end
  end
  return result
end

local function entry_paths(args, section, entry)
  args[#args + 1] = entry.path
  -- Porcelain gives both sides the same record. Only the side carrying the
  -- rename may touch the source path; an edit to the destination must not.
  local side = section == "staged" and entry.x or entry.y
  if side == "R" and entry.old then args[#args + 1] = entry.old end
  return args
end

local function paths(args, section, entry)
  args[#args + 1] = "--"
  return entry_paths(args, section, entry)
end

local function change_args(section)
  if section == "staged" then return { "reset", "-q" } end
  -- A literal pathspec for a deleted file still recurses if that path is now
  -- a directory. Unstaged rows can update tracked paths but must not add children.
  return { "add", section == "worktree" and "-u" or "-A" }
end

function M.change_section(root, section, entries)
  local pathspecs, seen = {}, {}
  for _, entry in ipairs(entries) do
    for _, path in ipairs(entry_paths({}, section, entry)) do
      if not seen[path] then
        seen[path] = true
        pathspecs[#pathspecs + 1] = ":(top,literal)" .. path
      end
    end
  end
  if #pathspecs == 0 then return end
  local args = change_args(section)
  vim.list_extend(args, { "--pathspec-from-file=-", "--pathspec-file-nul" })
  M.output(root, args, table.concat(pathspecs, "\0") .. "\0")
end

function M.change_file(root, section, entry)
  -- A path-only reset handles the empty index baseline on an unborn branch.
  M.output(root, paths(change_args(section), section, entry))
end

local diff_flags = {
  "--no-ext-diff", "--no-textconv", "--no-color", "--src-prefix=a/", "--dst-prefix=b/", "--unified=3",
}
function M.diff(root, section, entry)
  local args = vim.list_extend({ "diff" }, diff_flags)
  if section == "untracked" then
    args[#args + 1] = "--no-index"
    vim.list_extend(args, { "--", "/dev/null", entry.path })
    return M.output(root, args, nil, true)
  end
  if section == "staged" then args[#args + 1] = "--cached" end
  return M.output(root, paths(args, section, entry))
end

function M.log(root, limit)
  return backend.await("read_log", root, limit or 100)
end

function M.show(root, id)
  -- A first-parent patch retains ordinary unified hunk coordinates even
  -- when the original commit would have produced a combined merge diff.
  local args = vim.list_extend({ "show", "--format=fuller", "--patch", "--diff-merges=first-parent" }, diff_flags)
  return M.output(root, vim.list_extend(args, { id, "--" }))
end

function M.snapshot(root)
  -- write-tree records the actual index, including binary paths and submodules.
  local index = M.output(root, { "write-tree" })
  local branch = M.run(root, { "symbolic-ref", "-q", "HEAD" }).stdout
  local head = M.run(root, { "rev-parse", "--verify", "HEAD" }).stdout
  return index .. "\0" .. branch .. "\0" .. head
end

function M.commit(root, helper, dir, amend, callback)
  local args = amend and { "commit", "--amend" } or { "commit" }
  return vim.system(argv(args), {
    -- Give cancellation a process group, including Git's hooks and editor.
    detach = true,
    cwd = root,
    clear_env = true,
    env = environment({
      GIT_EDITOR = vim.fn.shellescape(helper),
      GLYPH_EDITOR_DIR = dir,
      GLYPH_EDITOR_PID = tostring(vim.fn.getpid()),
    }),
    text = true,
  }, vim.schedule_wrap(callback))
end

return M
