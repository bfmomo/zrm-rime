-- 删词屏蔽表共享读取（2027-01-01）
-- 原来只有 lua_filter@blacklist 读取 zrm_blacklist.txt；它之后的 no_initials、
-- single_priority、zrm_buffer 会自己合成/回收候选（三字词整码回填、奇数长码末字补齐、
-- 全双拼组句等），这些后置合成不经过 blacklist 过滤器，导致按 Shift+Delete 后候选仍反复
-- 出现。各生成器统一调用 is_blocked(code, text) 判断，确保删词对所有候选来源都生效。
local M = {}
local cache = { size = -1, set = {} }

local function blacklist_path()
  local appdata = os.getenv("APPDATA")
  if not appdata or appdata == "" then return nil end
  -- 统一用正斜杠：Windows 的 io.open 同样接受，MIRA/WSL 测试也能按同一路径读到
  return appdata .. "/Rime/zrm_blacklist.txt"
end

local function load_set(p)
  local set = {}
  local f = io.open(p, "r")
  if f then
    for line in f:lines() do
      local code, word = line:match("^([^\t]+)\t(.+)$")
      if code and word then set[code .. "\t" .. word] = true end
    end
    f:close()
  end
  return set
end

local function refresh()
  local p = blacklist_path()
  if not p then
    cache.size = -1; cache.set = {}
    return
  end
  local f = io.open(p, "r")
  if not f then
    cache.size = -1; cache.set = {}
    return
  end
  local size = f:seek("end") or 0
  f:close()
  if size ~= cache.size then
    cache.size = size
    cache.set = load_set(p)
  end
end

-- 精确行只屏蔽“该码下的该词”；* 行是删词时写的“全码屏蔽”：同一个词不论从
-- 双拼全码、三声母 sanzi 还是其它编码/合成路径出来都过滤（删一个词删全）。
-- 调用方在每个 filter 入口先 refresh() 一次，候选循环里的 is_blocked 只查内存表。
function M.is_blocked(code, text)
  local set = cache.set
  if set["*\t" .. text] then return true end
  if code and code ~= "" and set[code .. "\t" .. text] then return true end
  return false
end

function M.refresh() refresh() end

return M