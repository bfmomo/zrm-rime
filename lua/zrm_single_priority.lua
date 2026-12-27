-- 短码候选排布（2~4 码；1 码仍由 zrm_one_code 固定一级简码在首位）：
--   2~4 码（单字优先，默认，four_phrase_first=false）：
--         自造词/置顶词等显式词（最多 3 个）→ 全部整码单字（Rime 原频度序）
--         → 其余候选（Rime 原频度序）。
--   2~4 码（词语优先，four_phrase_first=true）：
--         自造词/置顶词/高频记忆词（最多 3 个）→ 其余严格保持 Rime 原始频度顺序。
--   1.5.7 的“末尾追加前两码单字”仍排在所有原始候选之后（两种模式都不提前）。
--
-- 2026-12-24 1.5.4：曾用“前3普通候选 + 最多2个整码单字进前5”的有界补位；1.5.8 初版
-- 的四码单字优先仍沿用它，用户反馈 wjyy 仍被 武警医院/外接音源/万应 排在 顽 前面。
-- 2026-12-26 1.5.8 修订：单字优先改为“保底前置后，全部整码单字按原频度排在普通词前”。
-- 2026-12-27 同版本再修订：用户要求把 2、3 码也并入同一个单字/词语优先开关。
-- 现在 2~4 码规则统一：单字优先 = top → 全部整码单字 → 其余原序；词语优先 = top →
-- Rime 原序。取消 3 码“至多5个单字先行”和 2 码“始终原序”的旧特例。调频优先仍透传。
-- 2026-12-27 再有用户反馈 ky：自动记忆的 user_table 高频词“可以”(c=185) 仍占 top。
-- 单字优先时 user_table 不再进入 top（显式自造/置顶保底仍在）；词语优先仍保留旧 top。
-- 开关见 lua/zrm_settings_def.lua 第4项及 zrm2000(.lite).schema.yaml 的 switches。
-- 自动记忆词（user_table）count<=5 不强制前置，让它按 Rime 学到的频度自然参与；
-- count>5 才进入最多 3 个的前置位。
local hint = require("zrm_hint")

-- 2026-12-27：单字优先只认 zrm_hint 的“标准主码”。输入 2/3 码时是标准全码的码前缀
-- （de 是的 debu 前缀）；4码时就是标准全码完全相等。词库在同一码下还收有
-- 容错/多形码单字（如 兼=jmbd，但也有 兼 jmbj 条目），它们不再算单字优先，
-- 留在原候选序列里与词同等调频。
local function single_char(t)
  local n = utf8.len(t)
  if n then return n == 1 end
  return #t <= 3
end

local function standard_single(text, typed, n, strict_full)
  if not (n == 4 and strict_full) then return single_char(text) end
  return hint[text] == typed
end

local learned_frequency = 5

local function learn_count(cand)
  -- rime-lua 的 Candidate 没有直接暴露 commit_count；真正的 Phrase.entry 才有。
  if type(cand.to_phrase) ~= "function" then return nil end
  local ok, phrase = pcall(cand.to_phrase, cand)
  if not ok or phrase == nil then return nil end
  local ok2, entry = pcall(function() return phrase.entry end)
  if not ok2 or entry == nil then return nil end
  local ok3, count = pcall(function() return entry.commit_count end)
  if ok3 and type(count) == "number" then return count end
  return nil
end

local function selfmade(cand)
  -- Candidate.type 在 rime-lua 里可能是表对象；除了比较类型名，还按注释标记和
  -- zrm_sanzi 的 math.huge quality 识别。置顶词注释带 📌，自动记忆词注释带 ☯。
  local ty = cand.type
  if ty == "pinned" then return true end
  local cm = cand.comment or ""
  if cm:find("\240\159\147\140", 1, true) ~= nil then return true end -- 📌
  if cand.quality == math.huge then return true end
  -- user_phrase 是自造三字词等显式词；user_table 才是 Rime 自动记忆的历史词。
  if ty == "user_phrase" then return true end
  if ty == "user_table" then
    local count = learn_count(cand)
    if count ~= nil then return count > learned_frequency end
    -- 极旧 rime-lua 未暴露 entry 时保留原判断。
    return cm:find("\226\152\175", 1, true) ~= nil
  end
  return false
end

-- 2026-12-25 1.5.7（第三轮）：2/3/4 码及 >4 码完整匹配候选之后，追加“首字单字”：
--   取前两码（前两码没有单字时退到第一码）在词库里的单字候选（频度序），
--   让用户不改编码就能接着按字选成词。只在未选字、光标在码尾、纯字母时追加；
--   已有同名单字不重复；追加发生在原有排序输出完成之后，不改变前面任何候选的顺序。
local mem = nil

local function has_selection(ctx)
  local comp = ctx.composition
  if comp == nil then return true end -- 纯 Lua 规则测试没有 composition：不追加
  local segs = comp:toSegmentation():get_segments()
  if #segs > 1 then return true end
  for _, sg in ipairs(segs) do
    local st = tostring(sg.status)
    if st == "kSelected" or st == "kConfirmed" then return true end
  end
  return false
end

local function should_append(ctx, typed, n)
  -- 2026-12-25 第三轮：3/4 码之外，多码（>4）也同样在词后追加首字单字；
  -- 2 码也适用（两码配不上单字时退到单码，见 append_prefix_singles）。
  if n < 2 then return false end
  if typed:match("^[a-z]+$") == nil then return false end
  local caret = ctx.caret_pos or n
  if caret ~= n then return false end
  if has_selection(ctx) then return false end
  return true
end

local function append_prefix_singles(typed, env, seen)
  if not mem then mem = Memory(env.engine, env.engine.schema) end
  local function add_for(code)
    if code == "" or not mem:dict_lookup(code, false, 200) then return false end
    local found = false
    for e in mem:iter_dict() do
      local tx = e.text or ""
      if utf8.len(tx) == 1 then
        found = true
        if not seen[tx] then
          seen[tx] = true
          yield(Phrase(mem, "table", 0, #code, e):toCandidate())
        end
      end
    end
    return found
  end
  if add_for(typed:sub(1, 2)) then return end
  add_for(typed:sub(1, 1))
end
local function filter(input, env)
  local ctx = env.engine.context
  local typed = ctx.input or ""
  local n = #typed
  local do_append = should_append(ctx, typed, n)
  -- 2026-12-27 同版本再修订：单字/词语优先开关覆盖 n==2、3、4，同一套规则。
  local four_phrase_first = ctx:get_option("four_phrase_first")
  if ctx:get_option("freq_first") or n < 2 or n > 4 then
    local seen = {}
    for cand in input:iter() do
      local tx = cand.text or ""
      if single_char(tx) then seen[tx] = true end
      yield(cand)
    end
    if do_append then append_prefix_singles(typed, env, seen) end
    return
  end

  local all = {}
  for cand in input:iter() do all[#all + 1] = cand end

  -- 候选的前置词最多 3 个：显式自造/置顶/高频自动记忆词（user_table count>5）。
  -- 词语优先时这 3 个都按原 top 保底；单字优先时改为“第1候选整码单字 +
  -- 第2位置最多保留一个高频/置顶词 + 其余整码单字 + 其余词”。这是用户对
  -- ky/vihv 的反馈：全部单字在前很好，但希望在 #2 留一个高频/置顶词。
  local top = {}
  for _, c in ipairs(all) do
    if #top >= 3 then break end
    if selfmade(c) then top[#top + 1] = c end
  end
  local taken = {}
  if four_phrase_first then
    for _, c in ipairs(top) do
      yield(c)
      taken[c] = true
    end
  else
    local singles = {}
    for _, c in ipairs(all) do
      if standard_single(c.text or "", typed, n, ctx.caret_pos == nil or ctx.caret_pos == n) then
        singles[#singles + 1] = c
      end
    end
    if #singles == 0 then
      -- 没有整码单字可优先时仍按旧 top 保底，避免把已置顶/自造词弄丢。
      for _, c in ipairs(top) do yield(c); taken[c] = true end
    else
      yield(singles[1]); taken[singles[1]] = true
      -- 第2候选保留“一个”高频/置顶词（取 top 中第一个非单字词）。
      for _, c in ipairs(top) do
        if not taken[c] and not standard_single(c.text or "", typed, n, ctx.caret_pos == nil or ctx.caret_pos == n) then
          yield(c); taken[c] = true
          break
        end
      end
      for i = 2, #singles do
        local c = singles[i]
        if not taken[c] then yield(c); taken[c] = true end
      end
    end
  end

  -- 其余候选保持 Rime 原始频度顺序。
  for _, c in ipairs(all) do
    if not taken[c] then yield(c) end
  end
  -- 1.5.7：完整匹配的原有排序全部输出后，再追加前两码（无单字再前一码）的首字单字。
  if do_append then
    local seen = {}
    for _, c in ipairs(all) do
      if single_char(c.text or "") then seen[c.text] = true end
    end
    append_prefix_singles(typed, env, seen)
  end
end

return filter