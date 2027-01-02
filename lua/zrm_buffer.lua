-- 2026-12-31：长句全双拼组句 + 鼠标点击缓冲行字词修改。
-- 1) 5 码以上纯双拼输入若过滤后没有覆盖整串的候选（Rime 只给了混入单码简码的整句），
--    用词典按全双拼逐词组合；没有词的位置按 2 码（奇数长末码 1 码）匹配单字兜底。
-- 2) 缓冲行显示的整句/词可被 TSF 鼠标点击：TSF 发送 Ctrl+Alt+z + 两位十进制字符序号
--    （0 起，缓冲行预览文字内），进入该字/词的修改候选；选候选时 TSF 发送
--    Ctrl+Alt+y + 一位页内序号，避免直接上屏，可继续点其它字词修改，最后空格/回车提交。
local kAccepted, kNoop = 1, 2
local blacklist = require("zrm_blacklist_store")
local shape_state = require("zrm_word_shape_state")
local abbrev = require("zrm_abbrev")
local hint = require("zrm_hint")
local hint_alt = require("zrm_hint_alt")
local shape_map = require("zrm_shape")
local PAGE_SIZE = 9
local MAX_WORD_CHARS = 2  -- 2027-01-02：切词只按单字/双字（原自然码式）
local MAX_SENTENCE_CHARS = math.huge  -- 2027-01-02：解除 12 字限制，整句/自动记忆词不限长度

-- 形码字符表（与 zrm_word_shape 同序构建，供双字首末形码匹配）。
local char_shape = {}
do
  local codes = {}
  for code in pairs(shape_map) do codes[#codes + 1] = code end
  table.sort(codes)
  for _, code in ipairs(codes) do
    for _, ch in ipairs(shape_map[code]) do
      if char_shape[ch] == nil then char_shape[ch] = code end
    end
  end
end

local state = {
  code = '', tokens = nil, text = '', edited = false,
  target = nil,
  cursor = nil, page = 0, shape = '',
  edit = false, edit_alts = nil, edit_page = 0, edit_click = 0,
  pick_mode = nil, pick = ''
}

local function reset_state()
  state.code = ''; state.tokens = nil; state.text = ''; state.edited = false
  state.target = nil
  state.cursor = nil; state.page = 0; state.shape = ''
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
local function build_tokens_dp(env, code, target, max_word_chars)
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
    local max_l = math.min(max_word_chars, m - i + 1)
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
        -- 词语只认完整双拼（2 字=4 码或 2×字数），不接受简拼/简码词；
        -- 奇数长末码不足以构成双拼词时退回单字切分。
        if #seg == 2 * l then
          local ents = lookup_entries(env, seg, l, 80)
          local bw, bwt = nil, nil
          local want = target_chars and table.concat(target_chars, '', i, j) or nil
          for _, e in ipairs(ents) do
            if (not want or e.text == want) and not abbrev.is_initial_code(e.text, seg) and
                (bw == nil or e.weight > bw) then
              bw = e.weight; bwt = e.text
            end
          end
          if bwt then chosen = { text = bwt, weight = bw or -100 } end
        end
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

-- 目标整句的用字仍按原有多词 DP 合成（避免把“输入法”切成“输入/发”）；
-- 光标切词只按最终文字的 1~2 字边界重建（单字/双字）。
local function build_tokens(env, code, target)
  if target then
    return build_tokens_dp(env, code, target, MAX_WORD_CHARS)
  end
  local text = build_tokens_dp(env, code, nil, 10)
  if not text then return nil end
  local ft, toks = build_tokens_dp(env, code, text, MAX_WORD_CHARS)
  if toks then return ft, toks end
  return nil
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

-- 2027-01-02：上行缓冲行光标/词内候选状态机（按原自然码交互）。
-- cursor 是上行文字中的字符边界（1 起；m+1 表示行尾）。
local function get_preedit_prefix(ctx)
  local prefix = ''
  local ok_pre, pre = pcall(function() return ctx:get_preedit() end)
  if ok_pre and pre then
    local out = {}
    for _, cp in utf8.codes(pre.text or '') do
      if cp < 0x4E00 or cp > 0x9FFF then break end
      out[#out + 1] = utf8.char(cp)
    end
    prefix = table.concat(out)
  end
  return prefix
end

local function token_at_cursor(st)
  if not st.tokens or not st.cursor then return nil end
  local m = utf8.len(st.text) or 0
  if st.cursor > m then return nil end
  return find_token(st.tokens, st.cursor)
end

-- 单个候选字形码（基础码之后的剩余部分）：单字查主码/次读音整码，双字取首末字首形码。
local function shape_suffix_for(text, base, toklen)
  if toklen == 1 then
    local full = hint[text]
    if full and #full > #base and full:sub(1, #base) == base then
      return full:sub(#base + 1)
    end
    local codes = hint_alt[text]
    if codes then
      for _, f in ipairs(codes) do
        if #f > #base and f:sub(1, #base) == base then return f:sub(#base + 1) end
      end
    end
    return nil
  end
  local chars = split_chars(text)
  if #chars < 2 then return nil end
  local a = char_shape[chars[1]]
  local b = char_shape[chars[#chars]]
  if not a or not b then return nil end
  return a:sub(1, 1) .. b:sub(1, 1)
end

local function token_entries(env, code, tok, want_shape)
  local out, seen = {}, {}
  local toklen = tok.e - tok.s + 1
  local seg = code:sub(tok.cs, tok.ce)
  local want = (want_shape or ''):lower()
  local function add(text)
    if text and text ~= '' and not seen[text] and
        (toklen < 2 or (not abbrev.is_initial_code(text, seg))) then
      local ok = true
      if want ~= '' then
        local sh = shape_suffix_for(text, seg, toklen)
        ok = sh ~= nil and sh:sub(1, #want) == want
      end
      if ok then
        seen[text] = true
        out[#out + 1] = { text = text }
      end
    end
  end
  add(tok.text)
  if toklen >= 2 and #seg ~= 2 * toklen then return out end
  local ents = lookup_entries(env, seg, toklen, 300)
  for _, e in ipairs(ents) do add(e.text) end
  return out
end

local function set_token_text(st, idx, text)
  local tok = st.tokens and st.tokens[idx]
  if not tok then return end
  local chars = split_chars(st.text)
  local parts = {}
  for i = 1, #chars do
    if i == tok.s then
      parts[#parts + 1] = text
    elseif i < tok.s or i > tok.e then
      parts[#parts + 1] = chars[i]
    end
  end
  st.text = table.concat(parts)
  tok.text = text
end

local function move_cursor_left(st)
  if not st.tokens or #st.tokens == 0 then return false end
  local m = utf8.len(st.text) or 0
  local idx = token_at_cursor(st)
  if not st.cursor or st.cursor > m then
    idx = #st.tokens
  else
    -- 到左头后回到右侧开头（最后一个字词）。
    if idx and idx > 1 then idx = idx - 1 else idx = #st.tokens end
  end
  if not idx then idx = #st.tokens end
  st.cursor = st.tokens[idx].s
  st.page = 0
  st.shape = ''
  return true
end

local function advance_cursor(st)
  local m = utf8.len(st.text) or 0
  local idx = token_at_cursor(st)
  if not idx then
    st.cursor = m + 1
    return
  end
  if idx < #st.tokens then
    st.cursor = st.tokens[idx + 1].s
  else
    st.cursor = m + 1
  end
  st.page = 0
  st.shape = ''
end

local function make_target_comment(st, text, full_line)
  local t = text or ''
  local body = t
  local code_disp = nil
  local m = utf8.len(t) or 0
  if st.cursor and st.tokens and st.cursor <= m then
    local idx = find_token(st.tokens, st.cursor)
    if idx then
      local tk = st.tokens[idx]
      local chars = split_chars(t)
      if tk.s >= 1 and tk.e <= #chars then
        local parts = {}
        for i = 1, #chars do
          if i == tk.s then parts[#parts + 1] = string.char(6) end
          parts[#parts + 1] = chars[i]
          if i == tk.e then parts[#parts + 1] = string.char(7) end
        end
        body = table.concat(parts)
      end
      code_disp = (st.code or ''):sub(tk.cs, tk.ce)
      local sh = st.shape or ''
      if sh ~= '' then code_disp = code_disp .. string.char(8) .. sh end
    end
  end
  if code_disp then body = body .. string.char(3) .. code_disp end
  return string.char(1) .. (full_line and string.char(4) or '') .. body
end

local function find_hidden_target_index(ctx)
  local comp = ctx.composition
  if not comp then return nil end
  local seg = comp:back()
  if not seg then return nil end
  local ok, n = pcall(function() return seg.menu and seg.menu:candidate_count() or 0 end)
  if not ok or not n or n <= 0 then return nil end
  for i = 0, n - 1 do
    local c = seg:get_candidate_at(i)
    local cm = c and c.comment or ''
    if type(cm) == 'string' and cm:sub(1, 1) == string.char(5) then return i end
  end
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
  local has_preview = false
  if cand and type(cand.comment) == 'string' and cand.comment:sub(1,1) == string.char(1) then has_preview = true end
  -- 当前缓冲行显示的是高亮候选；若之前已是编辑态，用 state.text（或高亮候选预览）对齐。
  -- 2027-01-01：长预览的当前候选只是首个词，缓冲行显示的却是整段文字；
  -- 此时用 state.text/state.tokens（整段）进入点选编辑，不按候选短文本对齐。
  local base_text, tokens
  if cand and target and not has_preview and (not state.tokens or cand.text ~= state.text) then
    tokens = nil
  end
  if state.tokens and state.code == code and state.text ~= '' and
      (state.edit or has_preview or not target or target == state.text) then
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

local function get_page_size(env)
  local ps = env.engine.schema.config:get_int('menu/page_size')
  if not ps or ps <= 0 then ps = PAGE_SIZE end
  return ps
end

local function page_token(env, dir)
  if not state.tokens then return end
  local idx = token_at_cursor(state)
  if not idx then return end
  local alts = token_entries(env, state.code, state.tokens[idx], state.shape)
  local ps = get_page_size(env)
  local pages = math.max(1, math.ceil(#alts / ps))
  local p = (state.page or 0) + dir
  if p < 0 then p = 0 end
  if p >= pages then p = pages - 1 end
  state.page = p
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
        local idx = kc - 0x30
        state.pick_mode = nil; state.pick = ''
        if state.edit and input == state.code then
          choose_alt(env, idx)
        else
          -- 长预览首候选带 \x01 预览注释，TSF 会按“编辑候选”发 Ctrl+Alt+Y；
          -- 非编辑态时按普通候选点击处理，正常选中该候选（不抢走鼠标选词）。
          local seg = ctx.composition and ctx.composition:back()
          if seg then
            local page_size = env.engine.schema.config:get_int('menu/page_size')
            if not page_size or page_size <= 0 then page_size = 9 end
            local sel = seg.selected_index or 0
            local page_start = math.floor(sel / page_size) * page_size
            if ctx:select(page_start + idx) then
              ctx:refresh_non_confirmed_composition()
            end
          end
        end
      else
        state.pick_mode = nil; state.pick = ''
      end
      return kAccepted
    end
    return kNoop
  end
  -- 2027-01-01：长预览点选改词后（state.edit 已退出、state.edited 保留），空格/回车
  -- 直接提交整段编辑后的缓冲文字，不再让候选条里的短词吃掉整句。
  -- 2027-01-02：TAB 形码筛选态下按键交给 word_shape / selector 处理。
  if shape_state.active and input ~= '' and not state.edit then return kNoop end
  -- 2027-01-02：光标在缓冲行字词上时可直接输入形码（不必按 TAB）：
  -- 形码只存在内存 state.shape，不写入 ctx.input，也不进入编码/用户词库。
  if not state.edit and input ~= '' and input == state.code and state.target and state.target ~= '' then
    local full0 = (state.text ~= '' and state.text or state.target)
    local m0 = utf8.len(full0) or 0
    if state.cursor and state.cursor <= m0 and token_at_cursor(state) then
      local repr0 = key_event:repr()
      if #repr0 == 1 and repr0 >= 'a' and repr0 <= 'z' then
        state.shape = (state.shape or '') .. repr0
        ctx:refresh_non_confirmed_composition()
        return kAccepted
      elseif (kc == 0x08 or repr0 == 'BackSpace') and (state.shape or '') ~= '' then
        state.shape = state.shape:sub(1, -2)
        ctx:refresh_non_confirmed_composition()
        return kAccepted
      end
    end
  end
  -- [ 由本处理器接管光标移动；] 在有光标词时翻当前词候选页，行尾/普通候选交给 key_binder 翻页。
  if not state.edit and input ~= '' and (kc == 0x5b or key_event:repr() == 'bracketleft') then
    if not (state.target and state.target ~= '') then return kAccepted end
  end
  -- 2027-01-02：上行缓冲行内光标。
  --   [ 左移到上一字词并切换下方编码（左端循环回右侧）；] 翻当前词候选页；
  --   光标在词上时空格填入下行首候选并右移到下一词；行尾空格交给 Rime 选候选 1（整句）；
  --   任何时候回车都提交修改后的整句。
  if not state.edit and input == state.code and state.target and state.target ~= '' then
    local full = (state.text ~= '' and state.text or state.target)
    local m = utf8.len(full) or 0
    if state.cursor == nil or state.cursor > m + 1 then state.cursor = m + 1 end
    local repr = key_event:repr()
    if kc == 0xff0d then
      env.engine:commit_text(full)
      ctx:clear()
      reset_state()
      return kAccepted
    elseif kc == 0x5b or repr == 'bracketleft' then
      if move_cursor_left(state) then
        ctx:refresh_non_confirmed_composition()
      end
      return kAccepted
    elseif kc == 0x5d or repr == 'bracketright' then
      if state.cursor <= m and token_at_cursor(state) then
        page_token(env, 1)
        ctx:refresh_non_confirmed_composition()
        return kAccepted
      end
      return kNoop
    elseif (kc == 0x2d or kc == 0x3d) and state.cursor <= m and token_at_cursor(state) then
      page_token(env, kc == 0x2d and -1 or 1)
      ctx:refresh_non_confirmed_composition()
      return kAccepted
    elseif kc == 0x20 then
      if state.cursor <= m then
        local idx = token_at_cursor(state)
        if idx and state.tokens then
          local alts = token_entries(env, state.code, state.tokens[idx], state.shape)
          local ps = get_page_size(env)
          local alt = alts[(state.page or 0) * ps + 1]
          if alt then
            set_token_text(state, idx, alt.text)
            state.edited = true
            state.shape = ''
            state.page = 0
            advance_cursor(state)
            ctx:refresh_non_confirmed_composition()
          end
          return kAccepted
        end
      end
      -- 行尾空格不拦截：交给 Rime 原生候选选择（候选 1 = 整句，保留学习链）。
      return kNoop
    elseif state.cursor <= m and kc >= 0x31 and kc <= 0x39 and not key_event:ctrl() and not key_event:alt() then
      local idx = token_at_cursor(state)
      if idx and state.tokens then
        local alts = token_entries(env, state.code, state.tokens[idx], state.shape)
        local ps = get_page_size(env)
        local alt = alts[(state.page or 0) * ps + (kc - 0x30)]
        if alt then
          set_token_text(state, idx, alt.text)
          state.edited = true
          state.shape = ''
          state.page = 0
          advance_cursor(state)
          ctx:refresh_non_confirmed_composition()
          return kAccepted
        end
      end
    end
  end
  -- 修改后无目标可挂时，回车也提交整段缓冲文字。
  if state.edited and input == state.code and state.text ~= '' and kc == 0xff0d then
    env.engine:commit_text(state.text)
    ctx:clear()
    reset_state()
    return kAccepted
  end
  if state.edit and input == state.code then
    if kc >= 0x31 and kc <= 0x39 then choose_alt(env, kc - 0x31); return kAccepted end
    if kc == 0xff55 or kc == 0x5b or kc == 0x2d then turn_page(env, -1); return kAccepted end
    if kc == 0xff56 or kc == 0x5d or kc == 0x3d then turn_page(env, 1); return kAccepted end
    if kc == 0xff1b then cancel_edit(env); return kAccepted end
    do
      local repr1 = key_event:repr()
      if #repr1 == 1 and repr1 >= 'a' and repr1 <= 'z' then return kAccepted end
    end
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
  blacklist.refresh()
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
  state.target = nil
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
  -- 2027-01-01：超过 12 字的整句不合成、不成候选；但原输入仍可按词/单字逐段选择累积到缓冲行，
  -- 因此一旦整串超过 12 字，后续也停止对“剩余码”再做整句合成（否则会机械拼出错误长句）。
  local too_long_sentence = letters and (#typed > 2 * MAX_SENTENCE_CHARS)
  local target_preview = nil
  local rem_start = 0
  -- 长句（>=8码）始终给出全双拼逐词+单字兜底整句（精简词典缺词时 Rime 的整句可能是错词/只出前缀）；
  -- 5~7 码只有单调“单字”候选、没有任何匹配词时才兜底，避免影响 cvuuqi 等逐字选词/造词流程。
  local synth_needed = letters and not mid and not has_sel and not has_symbol and not too_long_sentence and
      (n >= 8 or (n > 4 and not has_multi and not has_full))
  if synth_needed then
    if (not has_full or state.edited or n >= 8) then
      if not state.tokens or state.text == '' then
        local text, toks = build_tokens(env, typed, nil)
        if toks then state.text = text; state.tokens = toks; state.edited = false end
      end
      if state.tokens and (state.edited or not has_full or n >= 8)
          and (utf8.len(state.text) or 0) <= MAX_SENTENCE_CHARS then
        target_preview = state.text
      end
    end
  end
  -- 已有选中前缀（例如先选了“取消”）时，Rime 可能只给剩余码的首段候选而卡住；
  -- 从 preedit 末尾取剩余字母码，对剩余部分按同一规则合成整句候选（span 覆盖剩余全部输入）。
  if has_sel and letters and not mid and not has_symbol and not too_long_sentence then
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
    rem_start = start
    local rem = typed:sub(start + 1)
    local rn = #rem
    if rn > 0 and rn <= n then
      if rn >= 8 or (rn > 4 and not rmulti) then
        local text, toks = build_tokens(env, rem, nil)
        if toks and (utf8.len(text) or 0) <= MAX_SENTENCE_CHARS then
          target_preview = text
        end
      end
    end
  end
  -- 2027-01-01：超过 12 字的整句不进候选条，但缓冲行仍要显示按词拼出的整段预览。
  -- 复用 WeaselUI 的注释预览：候选条只显示当前词候选，上行显示前缀 + 整段剩余预览。
  local long_preview = nil
  if too_long_sentence and letters and not mid and not has_symbol then
    local start = 0
    if has_sel then
      for _, cd in ipairs(cands) do
        local p = cd._start or 0
        if p >= 0 and p < n and (p < start or start == 0) then start = p end
      end
    end
    if state.edited and state.code == typed and state.text ~= '' and not has_sel then
      -- 编辑后的整段文字保持住，不要被按码重算的默认预览覆盖。
      long_preview = state.text
    else
      local rem = typed:sub(start + 1)
      if #rem >= 2 and rem:match('^[a-z]+$') then
        local text, toks = build_tokens(env, rem, nil)
        if toks and text and utf8.len(text) and utf8.len(text) > 0 then long_preview = text end
      end
    end
  end
  if long_preview then target_preview = long_preview end
  -- 2027-01-02：自动记忆的整句（user_table）匹配整串输入时直接进上行目标，
  -- 不进下行候选位；普通整句候选同样只在上行显示。
  local learned_target = nil
  local rime_sentence_target = nil
  local rime_phrase_target = nil
  for _, cd in ipairs(cands) do
    local ty = tostring(cd.type)
    local tx = cd.text or ''
    local p = cd._start or 0
    local e = cd._end or n
    -- 把“语句”级（>4 字）的整句/自动记忆/整串词典短语提升为上行目标；2~4 字的造词、
    -- 学习词仍留在下行候选，避免造词/选词被吞。
    if (ty == 'user_table' or ty == 'sentence' or ty == 'table') and e == n and (p == rem_start or p == 0) and
        is_han_char(tx) and (utf8.len(tx) or 0) > 4 and (utf8.len(tx) or 0) <= MAX_SENTENCE_CHARS and
        not blacklist.is_blocked(typed, tx) then
      if ty == 'user_table' then
        learned_target = tx
        break
      elseif ty == 'sentence' then
        if not rime_sentence_target then rime_sentence_target = tx end
      elseif ty == 'table' and n >= 8 then
        if not rime_phrase_target then rime_phrase_target = tx end
      end
    end
  end
  if rime_phrase_target then target_preview = rime_phrase_target end
  if rime_sentence_target then target_preview = rime_sentence_target end
  if learned_target then target_preview = learned_target end
  -- 编辑后的整句保持住（即使 Rime 原始整句候选已不存在/已改字）。
  if state.edited and letters and not mid and not has_sel and state.code == typed and state.text ~= '' then
    target_preview = state.text
  end
  local pre_prefix = has_sel and get_preedit_prefix(ctx) or ''
  local full_target_text = nil
  local comment_target = target_preview
  local full_line = false
  if target_preview then
    full_target_text = pre_prefix .. target_preview
    if state.edited and state.code == typed and state.text ~= '' then
      full_target_text = state.text
      comment_target = state.text
      full_line = (pre_prefix ~= '')
    end
    if not state.tokens or state.text ~= full_target_text then
      local ft, toks = build_tokens(env, typed, full_target_text)
      if toks then
        state.code = typed; state.text = ft; state.tokens = toks
      end
    end
    state.target = full_target_text
    if comment_target == nil then comment_target = full_target_text; full_line = false end
    local m = utf8.len(state.text or '') or 0
    if state.cursor == nil or state.cursor > m + 1 then state.cursor = m + 1 end
    -- 已有已选前缀且光标移到前缀/缓冲行内部时，注释改用整行文本（\x04），
    -- 由 TSF 直接按整行显示，避免再重复拼接 preedit 前缀。
    if pre_prefix ~= '' and state.cursor <= m and state.text ~= '' then
      comment_target = state.text
      full_line = true
    end
  end
  -- 2027-01-01：目标已被删词黑名单屏蔽时不得作为上行预览/空格提交目标。
  if target_preview and blacklist.is_blocked(typed, target_preview) then
    target_preview = nil
  end
  -- 2027-01-02：整句候选恢复为首位候选（缓冲行整句复制到候选 1）；空格交给 Rime 原生选首位候选。
  local candidate_text = nil
  local genuine_target = nil
  if target_preview then
    candidate_text = target_preview
    if state.edited and state.code == typed and state.text ~= '' then
      candidate_text = state.text
      if pre_prefix ~= '' and candidate_text:sub(1, #pre_prefix) == pre_prefix and #candidate_text > #pre_prefix then
        candidate_text = candidate_text:sub(#pre_prefix + 1)
      end
    end
    local genuine_rank = 0
    for _, cd in ipairs(cands) do
      local ty = tostring(cd.type)
      local tx = cd.text or ''
      local p = cd._start or 0
      local e = cd._end or n
      local is_full = (ty == 'sentence' or ty == 'user_table' or ty == 'table') and
          (p == rem_start or p == 0) and e == n
      if is_full and tx == candidate_text and not blacklist.is_blocked(typed, tx) then
        local rank = (ty == 'user_table' and 3) or (ty == 'sentence' and 2) or 1
        if rank > genuine_rank then genuine_target = cd; genuine_rank = rank end
      end
    end
    local kept = {}
    for _, cd in ipairs(cands) do
      local ty = tostring(cd.type)
      local p = cd._start or 0
      local e = cd._end or n
      local is_full = (ty == 'sentence' or ty == 'user_table') and (p == rem_start or p == 0) and e == n
      if not is_full and cd ~= genuine_target then kept[#kept + 1] = cd end
    end
    cands = kept
  end
  -- 2027-01-02：光标在上行字词上时，下行列出该字词的同码候选；首个就是上行当前字词。
  if target_preview and state.tokens and state.cursor then
    local m = utf8.len(state.text or '') or 0
    if state.cursor <= m then
      local idx = token_at_cursor(state)
      if idx then
        local alts = token_entries(env, typed, state.tokens[idx], state.shape)
        local ps = get_page_size(env)
        local pages = math.max(1, math.ceil(#alts / ps))
        if state.page == nil or state.page < 0 then state.page = 0 end
        if state.page >= pages then state.page = pages - 1 end
        local start = state.page * ps + 1
        local stop = math.min(#alts, start + ps - 1)
        for i = start, stop do
          local a = alts[i]
          local cmt = ''
          if i == start then cmt = make_target_comment(state, comment_target, full_line) end
          local c = Candidate('table', 0, n, a.text, cmt)
          c.quality = 100000 - (i - start)
          yield(c)
        end
        return
      end
    end
  end
  if target_preview and candidate_text and candidate_text ~= '' then
    local cmt = make_target_comment(state, comment_target, full_line)
    local c1 = nil
    if genuine_target then
      c1 = ShadowCandidate(genuine_target, genuine_target.type, genuine_target.text, cmt, false)
    end
    if not c1 then
      c1 = Candidate('sentence', rem_start, n, candidate_text, cmt)
    end
    if c1 then
      c1.quality = 100000
      yield(c1)
    end
  end
  for _, cd in ipairs(cands) do
    local tx = cd.text or ''
    if not blacklist.is_blocked(typed, tx) then
      yield(cd)
    end
  end
end

return { processor = processor, filter = filter }
