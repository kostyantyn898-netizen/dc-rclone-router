-- Double Commander F5 / F6 router for rclone FUSE mounts.
--
-- If either the source or target panel points inside a mounted `fuse.rclone`
-- filesystem (auto-detected from /proc/self/mounts), delegates the copy/move
-- to `dc_rclone_transfer.sh` in a live terminal window with real-time progress.
-- Otherwise, falls back immediately to Double Commander's native cm_Copy / cm_Rename.
--
-- Hotkey parameters in shortcuts.scf (cm_ExecuteScript):
--   F5: <path>/dc_rclone_router.lua  copy  %"0%Ds  %"0%Dt  %"0%L
--   F6: <path>/dc_rclone_router.lua  move  %"0%Ds  %"0%Dt  %"0%L

local mode, src_dir, dst_dir, list_file = ...
local fallback = (mode == "move") and "cm_Rename" or "cm_Copy"

local function norm_path(p)
  if not p or p == "" then
    return ""
  end
  if p == "/" then
    return "/"
  end
  return (p:gsub("/+$", ""))
end

local function unescape_mount(s)
  return (s:gsub("\\([0-7][0-7][0-7])", function(oct)
    return string.char(tonumber(oct, 8))
  end))
end

local function is_under(path, root)
  if path == "" or root == "" then
    return false
  end
  if root == "/" then
    return path:sub(1, 1) == "/"
  end
  return path == root or path:sub(1, #root + 1) == root .. "/"
end

local function shell_quote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

local function get_rclone_mounts()
  local mounts = {}
  local f = io.open("/proc/self/mounts", "r") or io.open("/proc/mounts", "r")
  if not f then
    return mounts
  end
  for line in f:lines() do
    local _, mnt, fstype = line:match("^(%S+)%s+(%S+)%s+(%S+)")
    if fstype == "fuse.rclone" and mnt then
      mounts[#mounts + 1] = norm_path(unescape_mount(mnt))
    end
  end
  f:close()
  return mounts
end

local function in_any_mount(path, mounts)
  for i = 1, #mounts do
    if is_under(path, mounts[i]) then
      return true
    end
  end
  return false
end

local function read_valid_items(path)
  local items = {}
  if not path or path == "" then
    return items
  end
  local f = io.open(path, "r")
  if not f then
    return items
  end
  for line in f:lines() do
    line = line:gsub("\r$", "")
    if line ~= "" then
      local cleaned = norm_path(line)
      if cleaned ~= "" and cleaned ~= ".." and cleaned:sub(-3) ~= "/.." then
        items[#items + 1] = cleaned
      end
    end
  end
  f:close()
  return items
end

local function resolve_helper()
  local info = debug.getinfo(1, "S")
  local src = info and info.source or ""
  local this_file = src:match("^@(.+)$") or ""
  local dir = this_file:match("^(.*)/[^/]+$") or "."
  return dir .. "/dc_rclone_transfer.sh"
end

src_dir = norm_path(src_dir)
dst_dir = norm_path(dst_dir)

-- Only intercept real filesystem-to-filesystem transfers across distinct directories.
-- Same-directory F5/F6 (in-place duplicate/rename) and virtual FS (archives, SFTP plugins)
-- always stay with Double Commander's native commands.
if (mode ~= "copy" and mode ~= "move")
   or src_dir == "" or dst_dir == ""
   or src_dir:sub(1, 1) ~= "/" or dst_dir:sub(1, 1) ~= "/"
   or src_dir == dst_dir then
  DC.ExecuteCommand(fallback)
  return
end

local items = read_valid_items(list_file)
if #items == 0 then
  DC.ExecuteCommand(fallback)
  return
end

local mounts = get_rclone_mounts()
if #mounts == 0 then
  DC.ExecuteCommand(fallback)
  return
end

local involves_rclone = in_any_mount(dst_dir, mounts) or in_any_mount(src_dir, mounts)
if not involves_rclone then
  for i = 1, #items do
    if in_any_mount(items[i], mounts) then
      involves_rclone = true
      break
    end
  end
end

if not involves_rclone then
  DC.ExecuteCommand(fallback)
  return
end

local helper = resolve_helper()
local cmd = shell_quote(helper)
  .. " " .. shell_quote(mode)
  .. " " .. shell_quote(dst_dir)
  .. " " .. shell_quote(list_file)

local ok = os.execute(cmd)
-- Lua 5.1 returns 0 on success; Lua 5.2+ returns true.
if ok ~= true and ok ~= 0 then
  DC.ExecuteCommand(fallback)
end
