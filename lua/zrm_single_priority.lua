-- 短码候选排布（1 码由 zrm_one_code 固定一级简码首位；2/3 码固定规则；4 码两态）：
--   2027-01-01（按原自然码规则要求 + 申老大确认）：三态改两态，仅 4 码生效：
--   词优先（默认，word_first=false）：保留置顶词最高优先级；其余候选中取前 2 个双字词排在前，
--         剩余按 Rime 调频原序。
--   字优先（word_first=true）：保留置顶词最高优先级；其余候选中取前 2 个全码匹配（zrm_hint 标准全码）
--         的单字排在前，剩余按 Rime 调频原序。
--   2/3 码仍走固定二/三码简拼规则；>4 码原样透传（含 6 码三字回填排序）。
--   1.5.7 的“末尾追加前两码单字”仍排在所有原始候选之后（两态都不提前）。
--   置顶词由 pin_filter 放在最前；其自身若符合优先类型（双字词/全码单字）则占用前 2 名额。
local hint = require("zrm_hint")
local abbrev = require("zrm_abbrev")
local word_shape_state = require("zrm_word_shape_state")
local blacklist = require("zrm_blacklist_store")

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

local function is_pinned(cand)
  if tostring(cand.type) == "pinned" then return true end
  local cm = cand.comment or ""
  if cm:find("\240\159\147\140", 1, true) ~= nil then return true end -- 📌
  return false
end

local function is_han_single(text)
  if utf8.len(text) ~= 1 then return false end
  local cp = utf8.codepoint(text)
  return cp >= 0x4E00 and cp <= 0x9FFF
end

local function is_double_word(text)
  if utf8.len(text) ~= 2 then return false end
  for _, cp in utf8.codes(text) do
    if cp < 0x4E00 or cp > 0x9FFF then return false end
  end
  return true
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

local function collect_prefix_singles(typed, env, seen)
  if not mem then mem = Memory(env.engine, env.engine.schema) end
  local out = {}
  local function add_for(code)
    if code == "" or not mem:dict_lookup(code, false, 200) then return false end
    local found = false
    for e in mem:iter_dict() do
      local tx = e.text or ""
      if utf8.len(tx) == 1 and not blacklist.is_blocked(code, tx) then
        found = true
        if not seen[tx] then
          seen[tx] = true
          out[#out + 1] = Phrase(mem, "table", 0, #code, e):toCandidate()
        end
      end
    end
    return found
  end
  if add_for(typed:sub(1, 2)) then return out end
  add_for(typed:sub(1, 1))
  return out
end

local function append_prefix_singles(typed, env, seen)
  for _, c in ipairs(collect_prefix_singles(typed, env, seen)) do yield(c) end
end
-- 2026-12-27 晚 第二轮修订：上面的 append_prefix_singles 还会在末尾追加“前两码单字”。
-- 用户看的候选列表包含这些追加单字，所以统计“有几个单字”时要把它们也算上。
-- 只做计数（缓存字典遍历）；真正 yield 仍由 append_prefix_singles 完成。
local function count_extra_singles(typed, env, seen0)
  if not mem then mem = Memory(env.engine, env.engine.schema) end
  local seen = {}
  for k, v in pairs(seen0) do seen[k] = v end
  local count = 0
  local function count_for(code)
    if code == "" or not mem:dict_lookup(code, false, 200) then return false end
    local found = false
    for e in mem:iter_dict() do
      local tx = e.text or ""
      if utf8.len(tx) == 1 and not blacklist.is_blocked(code, tx) then
        found = true
        if not seen[tx] then seen[tx] = true; count = count + 1 end
      end
    end
    return found
  end
  if not count_for(typed:sub(1, 2)) then count_for(typed:sub(1, 1)) end
  return count
end

local function filter(input, env)
  local ctx = env.engine.context
  blacklist.refresh()
  local typed = ctx.input or ""
  -- 2026-12-27 Tab 辅助码筛选态：zrm_word_shape 已把列表收窄为匹配的首末形码词，
  -- 这里不再二次排布/追加前两码单字（否则 bhvu<Tab> 会混进 帮/棒/榜 等单字）。
  if word_shape_state.active and word_shape_state.base == typed then
    for cand in input:iter() do yield(cand) end
    return
  end
  local n = #typed
  -- 2027-01-01：旧版造词只记了 zrm_sanzi 简拼、没进 userdb 整码的三字词。
  -- 输入恰好是 6 字母完整双拼时，从 sanzi 表按读音反推出的整码候选置顶补回。
  if n == 6 then
    local sanzi = require("zrm_sanzi")
    local bag = sanzi.lookup_full and sanzi.lookup_full(typed)
    if bag then
      local texts = {}
      for text in pairs(bag) do texts[#texts + 1] = text end
      table.sort(texts)
      for _, text in ipairs(texts) do
        -- 2027-01-01：删词黑名单对这里回填的整码三字词同样生效，否则删掉的三字词
        -- （如 紫冉吗/崔孰奇）会绕过前面的 blacklist 过滤器又被置顶补回来。
        if not blacklist.is_blocked(typed, text) then
          local cc = Candidate("user_phrase", 0, n, text, "")
          cc.quality = math.huge
          yield(cc)
        end
      end
    end
  end
  local do_append = should_append(ctx, typed, n)
  -- 2026-12-27 (按原自然码规则确认)：二码、三码取消三态开关，统一走这条规则。
  --   「二码第三位放二码简拼，三码第三位放三码简拼」：取 Rime 原序里第一条
  --   纯简拼词（二码=双字词，三码=三字词，abbrev.is_initial_code）；设它为目标 J：
  --   - 候选里单字 >=2 个 → J 放第 3 位；恰好 1 个单字 → J 放第 2 位；
  --   - 一个单字都没有（无字）→ J 放第 1 位（往前调）。
  --   —— 即 J 的目标位次 = 1 + min(2, 单字候选总数)。
  --   这同时覆盖了 J 原来在 #1 的（ky 可以→会,快,可以；ji 坚持→给,及,坚持；
  --   jiy 检察院→期,记,检察院）和原来在后面的（de 第二→的,地,第二）。
  --   其余候选保持 Rime 原序；仅 4 码由 word_first（两态开关）控制。
  --   单字统计 = 原序里的单字 + 末尾还会 append_prefix_singles 追加的前两码单字（count_extra_singles）。
  if n == 2 or n == 3 then
    local all = {}
    for cand in input:iter() do all[#all + 1] = cand end
    local pick = nil
    local singles_total = 0
    for i, c in ipairs(all) do
      local tx = c.text or ""
      if single_char(tx) then singles_total = singles_total + 1 end
      if pick == nil and abbrev.is_initial_code(tx, typed) then pick = i end
    end
    -- 可见候选 = input 里的候选 + 末尾还会追加的前两码单字；单字总数两者都算。
    local seen0 = {}
    for _, c in ipairs(all) do
      local tx = c.text or ""
      if single_char(tx) then seen0[tx] = true end
    end
    if do_append then
      singles_total = singles_total + count_extra_singles(typed, env, seen0)
    end
    if pick then
      local target = 1 + math.min(2, singles_total)
      if target ~= pick then
        local c = table.remove(all, pick)
        if target > #all + 1 then target = #all + 1 end
        table.insert(all, target, c)
      end
    end
    local seen = {}
    for _, c in ipairs(all) do
      local tx = c.text or ""
      if single_char(tx) then seen[tx] = true end
    end
    if n == 2 then
      -- 2027-01-02 晚 3（用户）：两码输入时，若候选 1 不是单字而候选区存在单字，
      -- 把前 2 个单字提到第 1、2 位，所有非单字顺延到第 3 位及之后（其余保持原相对顺序）。
      local visible = {}
      for _, c in ipairs(all) do visible[#visible + 1] = c end
      if do_append then
        for _, c in ipairs(collect_prefix_singles(typed, env, seen)) do
          visible[#visible + 1] = c
        end
      end
      local first = visible[1] and (visible[1].text or "") or ""
      if first ~= "" and not single_char(first) then
        local chosen, chosen_idx = {}, {}
        for i, c in ipairs(visible) do
          local tx = c.text or ""
          if #chosen < 2 and is_han_single(tx) then
            chosen[#chosen + 1] = c
            chosen_idx[i] = true
          end
        end
        if #chosen > 0 then
          local reordered = {}
          for _, c in ipairs(chosen) do reordered[#reordered + 1] = c end
          for i, c in ipairs(visible) do
            if not chosen_idx[i] then reordered[#reordered + 1] = c end
          end
          visible = reordered
        end
      end
      for _, c in ipairs(visible) do yield(c) end
      return
    end
    for _, c in ipairs(all) do yield(c) end
    if do_append then append_prefix_singles(typed, env, seen) end
    return
  end

  if n < 2 or n > 4 then
    local seen = {}
    if n == 6 then
      -- 2027-01-01：旧版造词只记了 zrm_sanzi 简拼、没进 userdb 整码的三字词，
      -- 由 zrm_sanzi 按读音补出 6 字母完整双拼候选（type=user_phrase）；这里把
      -- 显式三字自造词排到前面，否则它排在 table_translator 的一长串单字之后。
      local front, rest = {}, {}
      for cand in input:iter() do
        local tx = cand.text or ""
        if single_char(tx) then seen[tx] = true end
        if tostring(cand.type) == "user_phrase" then
          front[#front + 1] = cand
        else
          rest[#rest + 1] = cand
        end
      end
      for _, c in ipairs(front) do yield(c) end
      for _, c in ipairs(rest) do yield(c) end
    else
      for cand in input:iter() do
        local tx = cand.text or ""
        if single_char(tx) then seen[tx] = true end
        yield(cand)
      end
    end
    if do_append then append_prefix_singles(typed, env, seen) end
    return
  end

  -- n == 4：两态排序（2027-01-01）。
  -- 置顶词永远最前；不够 2 个时再从其余候选中补齐；其余全部保持 Rime 调频原序。
  local all = {}
  for cand in input:iter() do all[#all + 1] = cand end
  local strict_full = (ctx.caret_pos == nil or ctx.caret_pos == n)
  local char_first = ctx:get_option("word_first") == true
  local taken = {}
  local function take(c)
    if c and not taken[c] then taken[c] = true; yield(c) end
  end
  local need = 2
  for _, c in ipairs(all) do
    if is_pinned(c) then
      take(c)
      local tx = c.text or ""
      if char_first then
        if standard_single(tx, typed, n, strict_full) then need = math.max(0, need - 1) end
      else
        if is_double_word(tx) then need = math.max(0, need - 1) end
      end
    end
  end
  if need > 0 then
    for _, c in ipairs(all) do
      if need <= 0 then break end
      if not taken[c] then
        local tx = c.text or ""
        local picked = false
        if char_first then
          picked = standard_single(tx, typed, n, strict_full)
        else
          picked = is_double_word(tx)
        end
        if picked then take(c); need = need - 1 end
      end
    end
  end
  for _, c in ipairs(all) do
    if not taken[c] then take(c) end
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
