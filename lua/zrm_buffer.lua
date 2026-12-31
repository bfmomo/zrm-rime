-- 2026-12-31：长句全双拼组句 + 鼠标点击缓冲行字词修改。
-- 1) 5 码以上纯双拼输入若过滤后没有覆盖整串的候选（Rime 只给了混入单码简码的整句），
--    用词典按全双拼逐词组合；没有词的位置按 2 码（奇数长末码 1 码）匹配单字兜底。
-- 2) 缓冲行显示的整句/词可被 TSF 鼠标点击：TSF 发送 Ctrl+Alt+z + 两位十进制字符序号
--    （0 起，缓冲行预览文字内），进入该字/词的修改候选；选候选时 TSF 发送
--    Ctrl+Alt+y + 一位页内序号，避免直接上屏，可继续点其它字词修改，最后空格/回车提交。
local kAccepted, kNoop = 1, 2
local PAGE_SIZE = 9
local MAX_WORD_CHARS = 10

local state = {
  code = '', tokens = nil, text = '', edited = false,
  edit = false, edit_alts = nil, edit_page = 0, edit_click = 0,
  pick_mode = nil, pick = ''
}

local function reset_state()
  state.code = ''; state.tokens = nil; state.text = ''; state.edited = false
  state.edit = false; state.edit_alts = nil; state.edit_page = 0; state.edit_click = 0
  state.pick_mode = nil; state.pick = ''
end

local function is_han_char(text)
  if text == '' then return false end
  for _, cp in utf8.codes(text) do
    if cp < 0x4E00 or cp > 0x9FFF then return false end
  end
  return true
end

local function split_chars(text)
  local out = {}
  for _, cp in utf8.codes(text) do
    out[#out + 1] = utf8.char(cp)
  end
  return out
end

local mem = nil
local function get_mem(env)
  if not mem then mem = Memory(env.engine, env.engine.schema) end
  return mem
end

-- 取某编码下指定字数的词条（weight 为词典对数概率，越大越常用），按词典原顺序去重。
local function lookup_entries(env, code, want_len, limit)
  local out, seen = {}, {}
  if code == '' then return out end
  local m = get_mem(env)
  if not m:dict_lookup(code, false, limit or 80) then return out end
  local i = 0
  for e in m:iter_dict() do
    i = i + 1
    local t = e.text or ''
    if utf8.len(t) == want_len and is_han_char(t) and not seen[t] then
      seen[t] = true
      out[#out + 1] = { text = t, weight = e.weight or -100 }
    end
    if i >= (limit or 80) then break end
  end
  return out
end

local function char_code_span(n, idx)
  local cs = 2 * (idx - 1) + 1
  local ce = 2 * idx
  if idx == math.floor((n + 1) / 2) and n % 2 == 1 then ce = n end
  return cs, ce
end

local function token_code_span(n, i, j)
  local cs = 2 * (i - 1) + 1
  local ce = 2 * j
  if j == math.floor((n + 1) / 2) and n % 2 == 1 then ce = n end
  return cs, ce
end

-- 全双拼组句/按目标文字重建分词。返回 text, tokens（tokens: s,e 字序 1 起，cs,ce 码位 1 起）。
local function build_tokens(env, code, target)
  local n = #code
  if n < 2 or code:match('^[a-z]+$') == nil then return nil end
  local m = math.floor((n + 1) / 2)
  if n % 2 == 0 and n ~= 2 * m then return nil end
  if n % 2 == 1 and n ~= 2 * m - 1 then return nil end
  local target_chars = nil
  if target then
    target_chars = split_chars(target)
    if #target_chars ~= m then return nil end
  end
  local best_score, best_toks, best_tok = {}, {}, {}
  best_score[m + 1] = 0; best_toks[m + 1] = 0
  for i = m, 1, -1 do
    local bs, bt, bk = nil, nil, nil
    local max_l = math.min(MAX_WORD_CHARS, m - i + 1)
    for l = 1, max_l do
      local j = i + l - 1
      local cs, ce = token_code_span(n, i, j)
      local seg = code:sub(cs, ce)
      local chosen = nil
      if l == 1 then
        local ents = lookup_entries(env, seg, 1, 80)
        if target_chars then
          local tc = target_chars[i]
          if is_han_char(tc) then
            local w = -100
            for _, e in ipairs(ents) do if e.text == tc then w = e.weight; break end end
            chosen = { text = tc, weight = w }
          end
        elseif #ents > 0 then
          local bw, bwt = nil, nil
          for _, e in ipairs(ents) do
            if bw == nil or e.weight > bw then bw = e.weight; bwt = e.text end
          end
          chosen = { text = bwt, weight = bw or -100 }
        end
      else
        local ents = lookup_entries(env, seg, l, 80)
        local bw, bwt = nil, nil
        local want = target_chars and table.concat(target_chars, '', i, j) or nil
        for _, e in ipairs(ents) do
          if (not want or e.text == want) and (bw == nil or e.weight > bw) then
            bw = e.weight; bwt = e.text
          end
        end
        if bwt then chosen = { text = bwt, weight = bw or -100 } end
      end
      if chosen and best_score[j + 1] ~= nil then
        local sc = chosen.weight + best_score[j + 1]
        local tc = 1 + best_toks[j + 1]
        if bs == nil or sc > bs + 1e-9 or (math.abs(sc - bs) <= 1e-9 and tc < bt) then
          bs, bt = sc, tc
          bk = { s = i, e = j, text = chosen.text, cs = cs, ce = ce, weight = chosen.weight }
        end
      end
    end
    if not bk then return nil end
    best_score[i] = bs; best_toks[i] = bt; best_tok[i] = bk
  end
  local tokens, parts = {}, {}
  local i = 1
  while i <= m do
    local t = best_tok[i]
    tokens[#tokens + 1] = t
    parts[#parts + 1] = t.text
    i = t.e + 1
  end
  return table.concat(parts), tokens
end

local function find_token(tokens, click_char)
  for idx, t in ipairs(tokens or {}) do
    if click_char >= t.s and click_char <= t.e then return idx end
  end
  return nil
end

local function make_alts(env, code, text, tokens, tok_idx, click_char)
  local t = tokens[tok_idx]
  local n = #code
  local chars = split_chars(text)
  local alts, seen = {}, {}
  local function add(variant, display)
    if variant and not seen[variant] then
      seen[variant] = true
      alts[#alts + 1] = { text = variant, display = display or variant }
    end
  end
  add(text, t.text)
  local toklen = t.e - t.s + 1
  if toklen > 1 then
    local ents = lookup_entries(env, code:sub(t.cs, t.ce), toklen, 100)
    for _, e in ipairs(ents) do
      if e.text ~= t.text then
        local v = table.concat(chars, '', 1, t.s - 1) .. e.text .. table.concat(chars, '', t.e + 1, #chars)
        add(v, e.text)
      end
    end
  end
  if click_char >= 1 and click_char <= #chars then
    local cs, ce = char_code_span(n, click_char)
    local ents = lookup_entries(env, code:sub(cs, ce), 1, 200)
    local cur = chars[click_char]
    for _, e in ipairs(ents) do
      if e.text ~= cur then
        local v = table.concat(chars, '', 1, click_char - 1) .. e.text .. table.concat(chars, '', click_char + 1, #chars)
        add(v, e.text)
      end
    end
  end
  return alts
end

local function current_ctx_candidate(env)
  local ctx = env.engine.context
  local ok, cand = pcall(function() return ctx:get_selected_candidate() end)
  if ok then return cand end
  return nil
end

local function enter_edit(env, click0)
  local ctx = env.engine.context
  local code = ctx.input or ''
  local n = #code
  if n < 2 or code:match('^[a-z]+$') == nil then return end
  local cand = current_ctx_candidate(env)
  local target = nil
  if cand and type(cand.text) == 'string' and is_han_char(cand.text) then target = cand.text end
  -- 当前缓冲行显示的是高亮候选；若之前已是编辑态，用 state.text（或高亮候选预览）对齐。
  local base_text, tokens
  if cand and target and (not state.tokens or cand.text ~= state.text) then
    tokens = nil
  end
  if state.tokens and state.code == code and state.text ~= '' and
      (state.edit or not target or target == state.text) then
    base_text, tokens = state.text, state.tokens
  end
  if not tokens then
    local t = target or (state.code == code and state.text ~= '' and state.text or nil)
    if not t then return end
    base_text, tokens = build_tokens(env, code, t)
    if not tokens then return end
    state.code = code; state.text = base_text; state.tokens = tokens
    -- 如果原来没有全双拼整句候选，进入编辑前把当前文字标为已编辑，退出后仍按缓冲组句显示。
    state.edited = true
  end
  local click_char = (tonumber(click0) or 0) + 1
  local m = #split_chars(state.text)
  if click_char < 1 then click_char = 1 end
  if click_char > m then click_char = m end
  local tok_idx = find_token(state.tokens, click_char)
  if not tok_idx then return end
  local alts = make_alts(env, code, state.text, state.tokens, tok_idx, click_char)
  if #alts == 0 then return end
  state.edit = true; state.edit_alts = alts; state.edit_page = 0; state.edit_click = click_char
  ctx:refresh_non_confirmed_composition()
end

local function cancel_edit(env)
  state.edit = false; state.edit_alts = nil; state.edit_page = 0
  env.engine.context:refresh_non_confirmed_composition()
end

local function choose_alt(env, idx0)
  if not state.edit or not state.edit_alts then return end
  local abs = state.edit_page * PAGE_SIZE + idx0 + 1
  local alt = state.edit_alts[abs]
  if not alt then return end
  state.text = alt.text; state.edited = true
  state.edit = false; state.edit_alts = nil; state.edit_page = 0
  -- 选完修改后重建分词，便于继续点击其它字词。
  local code = state.code
  local text, toks = build_tokens(env, code, state.text)
  if toks then state.text = text; state.tokens = toks end
  env.engine.context:refresh_non_confirmed_composition()
end

local function turn_page(env, dir)
  if not state.edit or not state.edit_alts then return end
  local pages = math.max(1, math.ceil(#state.edit_alts / PAGE_SIZE))
  local p = state.edit_page + dir
  if p < 0 then p = 0 end
  if p >= pages then p = pages - 1 end
  state.edit_page = p
  env.engine.context:refresh_non_confirmed_composition()
end

local function processor(key_event, env)
  if key_event:release() then return kNoop end
  local ctx = env.engine.context
  local input = ctx.input or ''
  local kc = key_event.keycode
  local ctrl, alt = key_event:ctrl(), key_event:alt()
  if ctrl and alt then
    if kc == 0x7a then  -- Ctrl+Alt+Z：缓冲行字符点击
      state.pick_mode = 'click'; state.pick = ''; return kAccepted
    elseif kc == 0x79 then  -- Ctrl+Alt+Y：编辑候选点选

      state.pick_mode = 'pick'; state.pick = ''; return kAccepted
    elseif state.pick_mode == 'click' then
      if kc >= 0x30 and kc <= 0x39 then
        state.pick = state.pick .. string.char(kc)
        if #state.pick >= 2 then
          local idx = tonumber(state.pick) or 0
          state.pick_mode = nil; state.pick = ''
          if state.code ~= input then
            state.code = input; state.tokens = nil; state.text = ''; state.edited = false; state.edit = false; state.edit_alts = nil
          end
          enter_edit(env, idx)
        end
      else
        state.pick_mode = nil; state.pick = ''
      end
      return kAccepted
    elseif state.pick_mode == 'pick' then
      if kc >= 0x30 and kc <= 0x39 then
        state.pick_mode = nil; state.pick = ''
        if state.edit and input == state.code then choose_alt(env, kc - 0x30) end
      else
        state.pick_mode = nil; state.pick = ''
      end
      return kAccepted
    end
    return kNoop
  end
  if state.edit and input == state.code then
    if kc >= 0x31 and kc <= 0x39 then choose_alt(env, kc - 0x31); return kAccepted end
    if kc == 0xff55 or kc == 0x5b or kc == 0x2d then turn_page(env, -1); return kAccepted end
    if kc == 0xff56 or kc == 0x5d or kc == 0x3d then turn_page(env, 1); return kAccepted end
    if kc == 0xff1b then cancel_edit(env); return kAccepted end
    if kc == 0x20 or kc == 0xff0d then
      local cand = current_ctx_candidate(env)
      local full = state.text
      if cand and type(cand.comment) == 'string' and cand.comment:sub(1, 1) == string.char(1) then
        full = cand.comment:sub(2)
      end
      env.engine:commit_text(full)
      ctx:clear()
      reset_state()
      return kAccepted
    end
  end
  return kNoop
end

local function is_symbol_like(text)
  if text == '鼠牛虎兔龙蛇马羊猴鸡狗猪' then return true end
  for _, cp in utf8.codes(text) do
    if cp < 0x4E00 or cp > 0x9FFF then return true end
  end
  return false
end

local function filter(input, env)
  local ctx = env.engine.context
  local typed = ctx.input or ''
  local n = #typed
  local letters = typed:match('^[a-z]+$') ~= nil
  local caret = ctx.caret_pos or n
  local mid = caret < n
  local has_sel = false
  local segs = ctx.composition:toSegmentation():get_segments()
  if #segs > 1 then has_sel = true end
  for _, sg in ipairs(segs) do
    local st = tostring(sg.status)
    if st == 'kSelected' or st == 'kConfirmed' then has_sel = true end
  end
  if state.code ~= typed then reset_state(); state.code = typed end
  if state.edit and state.edit_alts and letters and not mid and not has_sel then
    local start = state.edit_page * PAGE_SIZE + 1
    local stop = math.min(#state.edit_alts, start + PAGE_SIZE - 1)
    for i = start, stop do
      local alt = state.edit_alts[i]
      local c = Candidate('sentence', 0, n, alt.display, string.char(1) .. alt.text)
      c.quality = 100000
      yield(c)
    end
    return
  end
  local cands = {}
  local has_full = false
  local has_symbol = false
  local has_multi = false
  for cand in input:iter() do
    cands[#cands + 1] = cand
    local tx = cand.text or ''
    local pstart = cand._start or 0
    local span = (cand._end or 0) - pstart
    if span > 0 and (utf8.len(tx) or 0) >= 2 then has_multi = true end
    if pstart == 0 and span == n then
      has_full = true
      if tostring(cand.type) == 'zrm_datetime' or is_symbol_like(tx) then has_symbol = true end
    end
  end
  -- 长句（>=8码）始终给出全双拼逐词+单字兜底整句（精简词典缺词时 Rime 的整句可能是错词/只出前缀）；
  -- 5~7 码只有单调“单字”候选、没有任何匹配词时才兜底，避免影响 cvuuqi 等逐字选词/造词流程。
  local synth_needed = letters and not mid and not has_sel and not has_symbol and
      (n >= 8 or (n > 4 and not has_multi and not has_full))
  if synth_needed then
    if (not has_full or state.edited or n >= 8) then
      if not state.tokens or state.text == '' then
        local text, toks = build_tokens(env, typed, nil)
        if toks then state.text = text; state.tokens = toks; state.edited = false end
      end
      if state.tokens and (state.edited or not has_full or n >= 8) then
        local out, seen = {}, {}
        local c = Candidate('sentence', 0, n, state.text, '')
        c.quality = 100000
        out[#out + 1] = c; seen[state.text] = true
        for _, cd in ipairs(cands) do
          local tx = cd.text or ''
          if not seen[tx] then out[#out + 1] = cd; seen[tx] = true end
        end
        cands = out
      end
    end
  end
  -- 已有选中前缀（例如先选了“取消”）时，Rime 可能只给剩余码的首段候选而卡住；
  -- 从 preedit 末尾取剩余字母码，对剩余部分按同一规则合成整句候选（span 覆盖剩余全部输入）。
  if has_sel and letters and not mid and not has_symbol then
    local start = nil
    local rmulti = false
    for _, cd in ipairs(cands) do
      local tx = cd.text or ''
      local p = cd._start or 0
      local sp = (cd._end or 0) - p
      if sp > 0 and (utf8.len(tx) or 0) >= 2 then rmulti = true end
      if p >= 0 and p < n and (start == nil or p < start) then start = p end
    end
    if start == nil then start = 0 end
    local rem = typed:sub(start + 1)
    local rn = #rem
    if rn > 0 and rn <= n then
      if rn >= 8 or (rn > 4 and not rmulti) then
        local text, toks = build_tokens(env, rem, nil)
        if toks then
          local exists = false
          for _, cd in ipairs(cands) do
            local p = cd._start or 0
            local e = cd._end or 0
            if p == start and e == n and (cd.text or '') == text then exists = true end
          end
          if not exists then
            local c = Candidate('sentence', start, n, text, '')
            c.quality = 100000
            table.insert(cands, 1, c)
          end
        end
      end
    end
  end
  for _, cd in ipairs(cands) do yield(cd) end
end

return { processor = processor, filter = filter }
