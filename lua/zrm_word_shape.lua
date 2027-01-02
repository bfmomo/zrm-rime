-- 词语首末辅助码 + 单字形码（2026-12-24；2026-12-27 词语改 Tab；2026-12-28 单字/造词/切码形码统一 Tab）
--   码后按 Tab：
--   - 单字：候选注释显示该字主/次形码剩余部分；再按 1~2 位形码字母筛选（如 de{Tab}b 或 de{Tab}bu → 的）。
--   - 词语：显示首/末字主形码首字母；再按 1~2 位字母筛选（沿用原逻辑）。
--   - 造词/切码中（光标在活动段）：按 Tab 后敲形码字母，筛选当前活动段的单字/词语。
--   未按 Tab 时：单字 3/4 码整码可直接带形码（造词补形码/切码中间态以及长句不再自动吃形码）。
--   code<Tab>XY... → 前两位仍按辅助码处理；再按第三个字母时由 word_shape_processor
--               把当前选定候选上屏、清空状态，这第三个字母起作为下一个新词编码继续输入。
-- 只处理真实候选，不吃标点或普通无 Tab 输入。
local shape = require("zrm_shape")
local abbrev = require("zrm_abbrev")
local state = require("zrm_word_shape_state")
local hint = require("zrm_hint")
local hint_alt = require("zrm_hint_alt")
local char_shape = {}
local shape_codes = {}
for code in pairs(shape) do shape_codes[#shape_codes + 1] = code end
table.sort(shape_codes)
for _, code in ipairs(shape_codes) do
  for _, ch in ipairs(shape[code]) do
    if char_shape[ch] == nil then char_shape[ch] = code end
  end
end

local function chars_of(s)
  local t = {}
  for _, c in utf8.codes(s) do t[#t + 1] = utf8.char(c) end
  return t
end

local function aux2(text)
  local cs = chars_of(text)
  if #cs < 2 then return nil end
  local a = char_shape[cs[1]]
  local b = char_shape[cs[#cs]]
  if not a or not b then return nil end
  return a:sub(1, 1) .. b:sub(1, 1)
end

local function append_comment(cand, rest)
  local cm = cand.comment or ""
  if rest == "" then return cm end
  return (cm ~= "" and (cm .. " ") or "") .. rest
end

-- 多音字的 zrm_hint 只存主码（如 奇=jidk）；造词/切码剩下次读音的双拼（qi）时，
-- 主码前缀匹配不上会把“奇”整字筛掉（只剩只读 qidk 的异体“竒”）。
-- 这里查词典生成的次读音整码（奇=qidk），命中时返回 base 之后的剩余形码。
local function alt_shape_suffix(text, base)
  local codes = hint_alt[text]
  if not codes then return nil end
  for _, full in ipairs(codes) do
    if #full > #base and full:sub(1, #base) == base then
      return full:sub(#base + 1)
    end
  end
  return nil
end

-- 当前活动段（第一个 kGuess 段）。支持整串输入，也支持造词已选前段/切码光标在码中。
local function active_segment(ctx)
  local comp = ctx.composition
  if not comp then return nil end
  local segs = comp:toSegmentation():get_segments()
  for _, sg in ipairs(segs) do
    local st = tostring(sg.status)
    if st ~= "kSelected" and st ~= "kConfirmed" then
      local s = sg._start or sg["start"] or 0
      local e = sg._end or sg["end"] or s
      if e > s then return s, e end
    end
  end
  return nil
end

local function filter(input, env)
  local ctx = env.engine.context
  local typed = ctx.input or ""
  local seg_start, seg_end = active_segment(ctx)
  if not seg_start or not state.active or state.base ~= typed then
    for cand in input:iter() do yield(cand) end
    return
  end
  local caret = ctx.caret_pos or #typed
  if caret ~= seg_end then
    for cand in input:iter() do yield(cand) end
    return
  end
  local base = typed:sub(seg_start + 1, seg_end)
  if base == "" or base:match("^[a-z]+$") == nil then
    for cand in input:iter() do yield(cand) end
    return
  end
  local suffix = state.suffix or ""
  local want = suffix:lower()
  local low_kept = 0
  local kept = {}
  local originals = {}
  for cand in input:iter() do
    originals[#originals + 1] = cand
    local ty = tostring(cand.type)
    local text = cand.text or ""
    local nchar = utf8.len(text) or 0
    local covers = (cand._start or -1) == seg_start and (cand._end or -1) == seg_end
    if covers and ty ~= "sentence" and ty ~= "settings" then
      local sh = nil
      if nchar == 1 then
        local full = hint[text]
        if full and #full > #base and full:sub(1, #base) == base then
          sh = full:sub(#base + 1)
        else
          sh = alt_shape_suffix(text, base)
        end
      elseif nchar >= 2 then
        sh = aux2(text)
      end
      if sh and (want == "" or sh:sub(1, #want) == want) then
        local keep = true
        if abbrev.is_low_frequency(text, base, cand.quality) then
          if low_kept >= 2 then keep = false else low_kept = low_kept + 1 end
        end
        if keep then
          local rest = sh:sub(#want + 1)
          -- 2027-01-01：辅助码选出的候选必须保留原始 genuine 词条（直接改原 Phrase 的
          -- 展示字段），不能新建 SimpleCandidate；否则 Rime 的 Memorize 认不到词条，
          -- 造词只进 zrm_sanzi 的简拼、不进 userdb 的整串双拼码。直接产出原 Phrase。
          local comment = append_comment(cand, rest)
          local genuine = nil
          pcall(function() genuine = cand:get_genuine() end)
          local cc = nil
          if genuine then
            pcall(function() genuine.comment = comment end)
            pcall(function() genuine.preedit = base .. suffix end)
            pcall(function() genuine._start = seg_start; genuine._end = seg_end end)
            pcall(function() genuine.quality = cand.quality or 0 end)
            cc = genuine
          else
            cc = Candidate(ty, seg_start, seg_end, text, comment)
            cc.preedit = base .. suffix
            cc.quality = cand.quality or 0
          end
          kept[#kept + 1] = cc
        end
      end
    end
  end
  -- 2026-12-28：刚按 Tab、还没敲辅助码字母时，如果当前没有可筛的单字/词（例如整句长码），
  -- 保留原候选列表，不清空缓冲；随后 , . 移光标 / 继续打字都按原样工作。
  if #kept == 0 and want == "" then
    for _, c in ipairs(originals) do yield(c) end
  else
    for _, c in ipairs(kept) do yield(c) end
  end
end

return filter
