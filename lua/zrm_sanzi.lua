-- 三字自造词 → 三声母简码（2026-12-20）
-- 用户在 6 码（三字全双拼）下选的 3 字词，记下它的三声母；之后打
-- 三个声母（如 cuq → 崔淑其）就能出候选。数据存 user_data_dir/zrm_sanzi_initials.txt。
local pinyin = require("zrm_pinyin")
local hint = require("zrm_hint")
local hint_alt = require("zrm_hint_alt")

local store = {}          -- code -> { [text] = true }
local full_store = {}     -- 完整双拼音节码(6字母) -> { [text] = true }（旧 sanzi 记录回填）
local path = nil
local commit_conn = nil
local custom_store = {}   -- custom_phrase.txt: code -> { [text] = weight }
local custom_path = nil
local custom_size = -1

-- 2026-12-29：实时读取 custom_phrase.txt，右键造词写入后无需重新部署即可出词。
local function load_custom()
  local f = io.open(custom_path, 'r')
  if not f then custom_store = {}; custom_size = -1; return end
  local fsize = f:seek('end') or 0
  if fsize == custom_size then f:close(); return end
  custom_size = fsize
  custom_store = {}
  f:seek('set', 0)
  for line in f:lines() do
    if line:sub(1, 1) ~= '#' and line ~= '' then
      local text, code, weight = line:match('^([^\t]+)\t([^\t]+)\t?(%d*)')
      if text and code then
        local w = tonumber(weight) or 1000000
        for one in code:gmatch('%S+') do
          custom_store[one] = custom_store[one] or {}
          custom_store[one][text] = w
        end
      end
    end
  end
  f:close()
end

local function chars3(text)
  local t = {}
  for _, c in utf8.codes(text) do t[#t + 1] = utf8.char(c) end
  if #t ~= 3 then return nil end
  for _, ch in ipairs(t) do
    local cp = utf8.codepoint(ch)
    if cp < 0x4e00 or cp > 0x9fff then return nil end
  end
  return t
end

local function initials_of(text)
  local cs = chars3(text)
  if not cs then return nil end
  local out = {}
  for _, ch in ipairs(cs) do
    local py = pinyin[ch]
    if not py or #py < 2 then return nil end
    out[#out + 1] = py:sub(1, 1)
  end
  return table.concat(out)
end

local function add(code, text)
  if not code or not text then return end
  store[code] = store[code] or {}
  store[code][text] = true
end
-- 2027-01-01：三字词的简拼记录也要能在整串双拼码下找到（旧版造词丢词条时
-- 只写进了简拼表）。按每字在 zrm_hint / zrm_hint_alt 里的读音取 2 字母音节，
-- 生成 3×2=6 字母的候选码；纯追加，不改 zrm_sanzi_initials.txt 原格式。
local reading_cache = {}
local function readings(ch)
  local cached = reading_cache[ch]
  if cached then return cached end
  local seen, out = {}, {}
  local function add_code(code)
    if code and #code >= 2 then
      local syl = code:sub(1, 2)
      if not seen[syl] then seen[syl] = true; out[#out + 1] = syl end
    end
  end
  add_code(hint[ch])
  local alt = hint_alt[ch]
  if alt then for _, c in ipairs(alt) do add_code(c) end end
  reading_cache[ch] = out
  return out
end
local function rebuild_full()
  full_store = {}
  local words = {}
  for _, bag in pairs(store) do
    for text in pairs(bag) do words[text] = true end
  end
  for text in pairs(words) do
    local cs = chars3(text)
    if cs then
      local codes = { "" }
      local ok = true
      for _, ch in ipairs(cs) do
        local rs = readings(ch)
        if #rs == 0 then ok = false; break end
        local next_codes = {}
        for _, prefix in ipairs(codes) do
          for _, syl in ipairs(rs) do next_codes[#next_codes + 1] = prefix .. syl end
        end
        codes = next_codes
      end
      if ok then
        for _, code in ipairs(codes) do
          full_store[code] = full_store[code] or {}
          full_store[code][text] = true
        end
      end
    end
  end
end


local function load()
  local f = io.open(path, "r")
  if not f then return end
  for line in f:lines() do
    local code, text = line:match("^(%l+)\t(.+)$")
    if code and text then add(code, text) end
  end
  f:close()
end

local function save()
  local keys = {}
  for code in pairs(store) do keys[#keys + 1] = code end
  table.sort(keys)
  local f = io.open(path, "w")
  if not f then return end
  for _, code in ipairs(keys) do
    local texts = {}
    for text in pairs(store[code]) do texts[#texts + 1] = text end
    table.sort(texts)
    for _, text in ipairs(texts) do
      f:write(code .. "\t" .. text .. "\n")
    end
  end
  f:close()
end

local function init(env)
  path = rime_api.get_user_data_dir() .. "/zrm_sanzi_initials.txt"
  custom_path = rime_api.get_user_data_dir() .. "/custom_phrase.txt"
  load()
  rebuild_full()
  load_custom()
  commit_conn = env.engine.context.commit_notifier:connect(function(ctx)
    local text = ctx:get_commit_text() or ""
    if chars3(text) then
      local code = initials_of(text)
      if code then add(code, text); rebuild_full(); save() end
    end
  end)
end

local function fini(env)
  if commit_conn then commit_conn:disconnect(); commit_conn = nil end
end

local function func(input, seg, env)
  load_custom()
  local custom_bag = custom_store[input]
  if custom_bag then
    for text, weight in pairs(custom_bag) do
      local cc = Candidate("user_phrase", seg.start, seg._end, text, "")
      cc.quality = weight
      yield(cc)
    end
  end
  if #input == 3 then
    local bag = store[input]
    if not bag then return end
    for text in pairs(bag) do
      local cc = Candidate("user_phrase", seg.start, seg._end, text, "")
      cc.quality = math.huge
      yield(cc)
    end
    return
  end
  if #input == 6 then
    local bag = full_store[input]
    if not bag then return end
    for text in pairs(bag) do
      local cc = Candidate("user_phrase", seg.start, seg._end, text, "")
      cc.quality = math.huge
      yield(cc)
    end
  end
end

local function lookup_full(code)
  return full_store[code]
end

return { init = init, fini = fini, func = func, lookup_full = lookup_full }