local M = {}

local labels = {
  A = "added", M = "modified", D = "deleted", R = "renamed",
  C = "copied", T = "type changed", U = "unmerged",
}
local conflicts = {
  DD = "both deleted", AU = "added by us", UD = "deleted by them",
  UA = "added by them", DU = "deleted by us", AA = "both added", UU = "both modified",
}

function M.label(section, entry)
  if section == "untracked" then return nil end
  if section == "conflicts" then return conflicts[entry.x .. entry.y] or "unmerged" end
  local code = section == "staged" and entry.x or entry.y
  return labels[code] or "unknown"
end

return M
