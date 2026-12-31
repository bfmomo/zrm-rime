-- 输入超过 4 码时，隐藏“单声母词语”（声母缩写）候选。2026-12-20。
--   单声母词语 = 每字只取一声母的词：2字双声母、3字三声母、4字全声母、
--   5字以上前三末一，以及由单声母单字拼出来的整句候选。
--   双拼词、单字候选不动。4 码及以内仍按原有按码长分层规则显示。
local abbrev = require("zrm_abbrev")
local hint = require("zrm_hint")
local word_shape_state = require("zrm_word_shape_state")

-- 2026-12-31：汉字符号表 / 动态日期候选含非汉字（或整串生肖），不按双拼词长规则过滤。
local function is_symbol_like(text)
  if text == "鼠牛虎兔龙蛇马羊猴鸡狗猪" then return true end
  for _, cp in utf8.codes(text) do
    if cp < 0x4E00 or cp > 0x9FFF then return true end
  end
  return false
end

local mem = nil
-- 2026-12-29：奇数长度末尾一码按简码识别（通用组合，不依赖成词）。
-- 某些用户词库状态下 Rime 不生成整句 2n−1 候选；这里用前 n−1 码最佳多字词 +
-- 末字母作为简码能匹配的所有单字（码表 code=字母 的单字，按词频/词库顺序，最多前几个）自动拼句。
local function odd_tail_blacklisted(typed, text)
  local appdata = os.getenv("APPDATA")
  if not appdata or appdata == "" then return false end
  local f = io.open(appdata .. "\\Rime\\zrm_blacklist.txt", "r")
  if not f then f = io.open(appdata .. "/Rime/zrm_blacklist.txt", "r") end
  if not f then return false end
  local hit = false
  for line in f:lines() do
    if line == typed .. "\t" .. text or line == "*\t" .. text then hit = true; break end
  end
  f:close()
  return hit
end
local function synth_odd_tail(typed, env, seen)
  local n = #typed
  local last = typed:sub(n, n)
  if not mem then mem = Memory(env.engine, env.engine.schema) end
  local pre = typed:sub(1, n - 1)
  if #pre < 2 then return {} end
  -- 末字母按简码匹配所有单字（词库 code=该字母 的单字，按查找顺序取前 8 个）
  local tails = {}
  if mem:dict_lookup(last, false, 100) then
    for e in mem:iter_dict() do
      local tx = e.text or ""
      if utf8.len(tx) == 1 then tails[#tails + 1] = tx end
      if #tails >= 8 then break end
    end
  end
  if #tails == 0 then return {} end
  -- 前缀（双拼整码）取最佳多字词，最多 3 个
  local prefixes = {}
  if mem:dict_lookup(pre, false, 80) then
    for e in mem:iter_dict() do
      local tx = e.text or ""
      if (utf8.len(tx) or 0) >= 2 then prefixes[#prefixes + 1] = tx end
      if #prefixes >= 3 then break end
    end
  end
  if #prefixes == 0 then return {} end
  local out = {}
  for _, pt in ipairs(prefixes) do
    -- 每个前缀只补最靠前、未被删词黑名单屏蔽的那个简码末字（一→有→也…自动顺延），
    -- 避免一次冒出十几个生造组合干扰正常候选。
    for _, ct in ipairs(tails) do
      local combo = pt .. ct
      if not seen[combo] and not odd_tail_blacklisted(typed, combo) then
        seen[combo] = true
        local cc = Candidate("sentence", 0, n, combo, "")
        cc.quality = 100000
        out[#out + 1] = cc
        break
      end
    end
    if #out >= 3 then break end
  end
  return out
end
local function fallback(typed, env)
  -- 过滤后一个候选都不剩：按当前活动编码前缀给单字回落（2026-12-25 1.5.7）。
  -- 3/4 码无候选时先按前 2 码取匹配的单字（频度序）；前 2 码没有单字再退到第 1 码。
  -- 候选的 span 就是实际吃掉的码长（2 或 1）：选中后 Rime 自动把剩下的码作为
  -- 下一组候选（选字成词）。>4 码沿用“首音节双拼切字”，并同样按活动段取码。
  if not mem then mem = Memory(env.engine, env.engine.schema) end
  local ctx = env.engine.context
  local seg = ctx.composition:back()
  local st = (seg and seg._start) or 0
  local caret = ctx.caret_pos or #typed
  if caret > #typed then caret = #typed end
  local active = typed:sub(st + 1, caret):gsub("%s+", "")
  local function try_prefix(code)
    if code == "" then return false end
    if not mem:dict_lookup(code, false, 200) then return false end
    local found = false
    for e in mem:iter_dict() do
      if utf8.len(e.text or "") == 1 then
        found = true
        yield(Phrase(mem, "table", st, st + #code, e):toCandidate())
      end
    end
    return found
  end
  if #active >= 2 and try_prefix(active:sub(1, 2)) then return end
  try_prefix(active:sub(1, 1))
end

local function filter(input, env)
  local typed = env.engine.context.input or ""
  -- 2026-12-27 Tab 辅助码筛选态：候选已由 zrm_word_shape 收窄，不再按 4 码简拼/整句规则二次过滤。
  if word_shape_state.active and word_shape_state.base == typed then
    for cand in input:iter() do yield(cand) end
    return
  end
  local n = #typed
  local letters = typed:match("^[a-z]+$") ~= nil
  local caret_pos = env.engine.context.caret_pos or n
  local mid = caret_pos < n
  -- 2~4 码正常字母输入：纯简拼候选的限额（2码4个、3码3个、4码2个）。
  local quota = nil
  if letters and n >= 2 and n <= 4 then quota = abbrev.abbrev_quota(n) end
  -- 造词/切分的编辑中间态：光标左侧是正在选的编码，右侧是尚未处理的后续码。
  -- 此时 Rime 会按左段返回整段简拼词；用三声母/四声母缩写当选字会误导造词，
  -- 必须屏蔽。同时，Rime 对完整四码单字（如顽=wj yy，光标在 wjyy|di）只给出
  -- 首音节 span2 的临时候选，选中会把后两位 yy 留在缓冲区。若 zrm_hint 证明
  -- 单字的完整码以当前左段开头，就把它补成覆盖整个左段 span，选中一次吃完整段。
  if n <= 3 then
    -- 2/3 码：纯简拼候选（码=各字读音首码）按码长限额，按 Rime 原始频度取前 N 个；
    -- 其它候选不动。非正常形态（含单引号辅助码等）保留旧“低频简拼最多2个”。
    local kept_abbrev, low_kept = 0, 0
    local any = false
    for cand in input:iter() do
      any = true
      local text = cand.text or ""
      local code = (cand.preedit or ""):gsub("%s+", "")
      if code == "" then code = typed end
      local drop = false
      if abbrev.is_initial_code(text, code) then
        if quota then
          if kept_abbrev >= quota then drop = true else kept_abbrev = kept_abbrev + 1 end
        elseif abbrev.is_low_frequency(text, code, cand.quality) then
          if low_kept >= 2 then drop = true else low_kept = low_kept + 1 end
        end
      end
      if not drop then yield(cand) end
    end
    -- 3 码过滤后没有候选：按前两码（没有单字再按前一码）出单字回落。
    if n == 3 and letters and not any then fallback(typed, env) end
    return
  end
  local segs0 = env.engine.context.composition:toSegmentation():get_segments()
  local has_sel0 = #segs0 > 1
  for _, sg in ipairs(segs0) do
    local st = tostring(sg.status)
    if st == "kSelected" or st == "kConfirmed" then has_sel0 = true end
  end
  -- 只处理尚未选字的光标切分态；已有缓冲字的造词走下方原逻辑。
  local split_active = (mid and letters and caret_pos >= 3 and not has_sel0) and typed:sub(1, caret_pos) or nil
  local kept = {}
  local kept_abbrev, low_abbrev_kept = 0, 0
  local has_full_kept = false
  local full_sentences = {}
  for cand in input:iter() do
    local text = cand.text or ""
    local code = (cand.preedit or ""):gsub("%s+", "")
    local nchar = utf8.len(text) or 0
    local is_symbol = (tostring(cand.type) == "zrm_datetime") or is_symbol_like(text)
    -- 2026-12-31：Rime 组句会混合单字简码与多字词（如 18 码可组出 11 字整句），
    -- 不再用“码长≈2×字数”把整句候选误杀；否则长编码只出前半段、空格后文字被截住。
    local is_sentence = (tostring(cand.type) == "sentence")
    local pstart = cand._start or 0
    local span = (cand._end or 0) - pstart
    if n >= 8 and letters and not mid and not has_sel0 and is_sentence and span == n then
      full_sentences[#full_sentences + 1] = cand
    end
    if code == "" and span > 0 then
      -- Phrase 候选没有 preedit，用 span 对应的输入码补上
      code = typed:sub(pstart + 1, pstart + span):gsub("%s+", "")
    end
    if n == 6 and letters and not has_sel0 and nchar == 1 and span >= 3 and span < n then
      -- 6码造词：单字候选的形码 span 改挂 2 码双拼 span（原位保留，排名不变）
      -- 关键：候选的 preedit 必须同步改短，否则 preedit(vhw)+剩余(wulq) 拼成 "vhw wulq"（多一个 w）！
      -- 注意 cand.preedit 只读（赋值被静默忽略）。ShadowCandidate 也没有 preedit 参数
      -- （第5参是 inherit_comment bool）→ 用 Candidate() 新建 SimpleCandidate 才能设 preedit。
      local newpre = typed:sub(pstart + 1, pstart + 2)
      if (cand.preedit or "") == newpre then
        cand._end = pstart + 2
      else
        local sc = Candidate(cand.type, pstart, pstart + 2, cand.text, cand.comment)
        sc.preedit = newpre
        cand = sc
      end
      span = 2
      code = newpre
    end
    local drop = false
    if split_active and span < caret_pos then
      if nchar == 1 then
        -- 2026-12-28：切码补形码必须按 Tab；未按 Tab 时切码段只认纯双拼前两码，
        -- 不再凭 zrm_hint 自动把光标的 3/4 码当形码前缀。
        local pstart0 = cand._start or 0
        if pstart0 ~= 0 or caret_pos ~= 2 then
          drop = true
        end
      end
    end
    if mid and not (word_shape_state.active and word_shape_state.base == typed) and nchar == 1 and span > 2 then
      drop = true  -- 切码中间态未按 Tab：不自动把多出来的码当形码
    end
    if split_active and not drop and nchar >= 2 and code ~= "" and abbrev.is_initial_code(text, code) then
      -- 中间态只保留真正的全双拼词/单字；三声母、四声母等纯简拼词一律不出现。
      drop = true
    end
    if n == 4 and letters and not mid then
      -- 4 码：只留双拼双字词 + 单字（2码，或在没有已选段时整码 4 码形码单字），
      -- 不要 双拼+简拼混合 的多字词；已有已选段（造词/切码）时补形码要用 Tab。
      local ok4 = is_symbol or (nchar == 2 and span == 4) or (nchar == 1 and (span == 2 or (span == n and not has_sel0)))
      if not ok4 and code ~= "" and abbrev.is_initial_code(text, code) then ok4 = true end  -- 纯简拼（如 中华武术/市场经济）放行
      if tostring(cand.type) == "pinned" or tostring(cand.type) == "user_phrase" then ok4 = true end  -- 置顶词/自造词放行
      if nchar == 0 or not ok4 then drop = true end
    elseif n > 4 and letters and not mid then
      -- 四码以上：只留纯双拼候选 —— 码长=2×字数，或奇数长码 2n−1（末尾一码按简码识别；全声母字/句不要）
      local oklen = is_symbol or (span == 2 * nchar) or (nchar >= 2 and span == 2 * nchar - 1)  -- 奇数长度：末尾单字母按简码
      if nchar == 0 or not oklen then
        drop = true
      end
      if not drop and code ~= "" and abbrev.is_initial_code(text, code) then
        drop = true  -- 单声母词语（兜底）
      end
    end
    if not drop and not is_symbol and abbrev.is_initial_code(text, code) then
      if quota then
        -- 4 码纯简拼候选统一限额 2 个（按 Rime 原始频度保留前位）。
        if kept_abbrev >= quota then drop = true else kept_abbrev = kept_abbrev + 1 end
      elseif abbrev.is_low_frequency(text, code, cand.quality) then
        -- 其它形态（单引号辅助码 / 中间态 / >4 码残留）：旧的“低频纯简拼最多2个”。
        if low_abbrev_kept >= 2 then drop = true else low_abbrev_kept = low_abbrev_kept + 1 end
      end
    end
    if not drop then
      kept[#kept + 1] = cand
      if span == n and nchar >= 2 then has_full_kept = true end
    end
  end
  -- 2026-12-31：Rime 组句会混合单字简码与多字词（如 18 码可组出 11 字整句），
  -- 若本次没有任何整串候选（纯双拼整句缺失），兜底保留覆盖全部输入的 sentence 候选，
  -- 避免只出前半段、空格后把后面的文字截住；已有纯双拼整句时维持原排序不动。
  if n >= 8 and letters and not mid and not has_sel0 and not has_full_kept and #full_sentences > 0 then
    local merged, seen_text = {}, {}
    for _, c in ipairs(full_sentences) do
      local tx = c.text or ""
      if not seen_text[tx] then merged[#merged + 1] = c; seen_text[tx] = true end
    end
    for _, c in ipairs(kept) do
      local tx = c.text or ""
      if not seen_text[tx] then merged[#merged + 1] = c; seen_text[tx] = true end
    end
    kept = merged
    has_full_kept = true
  end
  if n > 4 and n % 2 == 1 and letters and not mid and not has_sel0 and not has_full_kept then
    local seen = {}
    for _, c in ipairs(kept) do seen[c.text or ""] = true end
    local synth = synth_odd_tail(typed, env, seen)
    if #synth > 0 then
      for _, c in ipairs(kept) do seen[c.text or ""] = true end
      local merged = {}
      for _, c in ipairs(synth) do merged[#merged + 1] = c end
      for _, c in ipairs(kept) do merged[#merged + 1] = c end
      kept = merged
    end
  end
  if #kept > 0 then
    -- 造词中（已有已选缓冲字）：把单字候选提到最前，方便直接选下一字。
    -- 2026-12-22：提前的条件从「span==2」改为「完整覆盖当前活动段的已敲编码」。
    -- 原因：选崔后接着补形码，活动段是 uud（敲了 d）或 uudu（敲了 du）。输入 uudu 时
    -- Rime 的候选表里除了 span=4 的 淑(uudu) 以外，还有一批只挂 "uu" 的 span=2 候选
    -- （淑 也在其中，是前缀码的旧候选）。按旧条件它们被提到最前；选中 span=2 的 淑
    -- 只吃掉 uu，剩下的 du 留在 qi 前面 → 崔淑du‸qi│1 都 …（造词卡住）。
    -- 用活动段长度 alen 代替 2：uu→2（和原来完全一样）、uud→3、uudu→4。
    local has_sel = false
    local segs = env.engine.context.composition:toSegmentation():get_segments()
    if #segs > 1 then has_sel = true end
    for _, sg in ipairs(segs) do
      local st = tostring(sg.status)
      if st == "kSelected" or st == "kConfirmed" then has_sel = true end
    end
    if has_sel and n > 4 and letters then
      local asg = env.engine.context.composition:back()
      local alen, astart = 0, -1
      if asg and asg._start ~= nil then
        alen = (asg._end or asg._start) - asg._start
        astart = asg._start
      end
      if alen <= 0 then alen, astart = 2, nil end
      local front, rest = {}, {}
      for _, c in ipairs(kept) do
        local tx = c.text or ""
        local nch = utf8.len(tx) or 0
        local sp = (c._end or 0) - (c._start or 0)
        local full = sp == alen and (astart == nil or (c._start or 0) == astart)
        if nch == 1 and full then front[#front + 1] = c else rest[#rest + 1] = c end
      end
      for _, c in ipairs(front) do yield(c) end
      for _, c in ipairs(rest) do yield(c) end
    else
      for _, c in ipairs(kept) do yield(c) end
    end
  elseif letters then
    fallback(typed, env)
  end
end


local select_conn = nil
local update_conn = nil
-- 2026-12-26 同版本修订：用 ] 翻页到“追加单字”区时自动切码。
-- wjdi 初始是完整 4 码；按 ] 翻到 弯/丸/婉… 时，输入内容与光标都没变，只是高亮候选
-- 从词变成了单字（span=2）。此时自动把光标设到该候选的 span 末端（wj|di），
-- 后续就能像用逗号切码一样输入形码：yy → wjyy|di → 候选 顽/魭…。
-- 只在“同一 input+caret、候选文字变了、新候选是单字、span 小于末尾、尚无已选段”时
-- 触发；正在打字/正常用数字选字不触发，已有 1.5.5 的 select_notifier 保持不变。
local notice_input, notice_caret, notice_text = nil, nil, nil
local auto_split_guard = false
local function on_update_notice(ctx)
  local cand = ctx:get_selected_candidate()
  local text = cand and cand.text or nil
  local input = ctx.input or ""
  local caret = ctx.caret_pos or #input
  local same_state = notice_input == input and notice_caret == caret
  local was_other = notice_text ~= nil and notice_text ~= text
  notice_input, notice_caret, notice_text = input, caret, text
  if auto_split_guard or not same_state or not was_other then return end
  if not text or utf8.len(text) ~= 1 then return end
  if not input:match("^[a-z]+$") then return end
  if caret ~= #input then return end
  local target = cand._end
  if type(target) ~= "number" or target <= 0 or target >= caret then return end
  local segs = ctx.composition:toSegmentation():get_segments()
  if #segs > 1 then return end
  for _, sg in ipairs(segs) do
    local st = tostring(sg.status)
    if st == "kSelected" or st == "kConfirmed" then return end
  end
  auto_split_guard = true
  ctx.caret_pos = target
  auto_split_guard = false
end
local function init(env)
  notice_input, notice_caret, notice_text = nil, nil, nil
  auto_split_guard = false
  update_conn = env.engine.context.update_notifier:connect(on_update_notice)
  select_conn = env.engine.context.select_notifier:connect(function(ctx)
    local input = ctx.input or ""
    local n = #input
    if n <= 4 then return end
    local segs = ctx.composition:toSegmentation():get_segments()
    if #segs < 2 then return end
    local last = segs[#segs]
    local st = tostring(last.status)
    if st == "kSelected" or st == "kConfirmed" then return end
    if ctx.caret_pos ~= n then return end
    local seltext = nil
    for i = #segs, 1, -1 do
      if tostring(segs[i].status) == "kSelected" then
        local c = segs[i]:get_selected_candidate()
        if c then seltext = c.text end
        break
      end
    end
    if not seltext or (utf8.len(seltext) or 0) ~= 1 then return end
    local stpos = last._start or last.start or 0
    local np = stpos + 2
    if np < n then ctx.caret_pos = np end
  end)
end

return { init = init, func = filter }
