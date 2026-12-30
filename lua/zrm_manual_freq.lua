-- 手动调频（2026-12-29）：Shift+滚轮调整候选词频，结果存 user_data_dir/zrm_freq.txt。
-- 每行：编码<TAB>候选词<TAB>偏移（正数=提前，负数=延后，按轮次累计）。
-- 过滤器只调整非置顶候选的位置（置顶候选保持最前），不改变候选文字与其它属性。
local path = nil
local by_code = {}

local function load()
  local f = io.open(path, 'r')
  if not f then by_code = {}; return end
  by_code = {}
  f:seek('set', 0)
  for line in f:lines() do
    local code, text, delta = line:match('^([^\t]+)\t([^\t]+)\t(-?%d+)$')
    if code and text and delta then
      by_code[code] = by_code[code] or {}
      by_code[code][text] = tonumber(delta) or 0
    end
  end
  f:close()
end

local function filter(input, env)
  local ctx = env.engine.context
  if not ctx or not ctx.composition then
    for cand in input:iter() do yield(cand) end
    return
  end
  load()
  local code = (ctx.input or ''):gsub('%s+', '')
  local scores = by_code[code]
  if not scores then
    for cand in input:iter() do yield(cand) end
    return
  end
  local list = {}
  for cand in input:iter() do list[#list + 1] = cand end
  -- 保留最前面的置顶候选（type=pinned）位置不变，只对后续候选做稳定排序
  local first = 1
  while first <= #list and tostring(list[first].type) == 'pinned' do
    first = first + 1
  end
  local items = {}
  for i = first, #list do
    local s = scores[list[i].text or ''] or 0
    items[#items + 1] = { cand = list[i], order = i, score = s, rank = (i - first) - s }
  end
  table.sort(items, function(a, b)
    if a.rank ~= b.rank then return a.rank < b.rank end
    if a.score ~= b.score then return a.score > b.score end
    return a.order < b.order
  end)
  for i = 1, first - 1 do yield(list[i]) end
  for _, it in ipairs(items) do yield(it.cand) end
end

local function init(env)
  path = rime_api.get_user_data_dir() .. '/zrm_freq.txt'
  load()
end

local function fini(env)
  by_code = {}
end

return { init = init, fini = fini, func = filter }
