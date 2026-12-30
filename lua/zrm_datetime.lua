-- 汉字符号表动态日期/时间（周志农资料 13-hzfh.txt，2026-12-31）
-- 模板内的 # 为原表动态标记，不输出；$year/$month/$day/$fullhour/$minute/$second
-- 为数字，#_cn 为中文数字；dqxq=星期、dqrq=日期、dqsj=日期时间。
local CN_DIGIT = { "〇", "一", "二", "三", "四", "五", "六", "七", "八", "九" }
local WEEKDAY = { [1] = "日", [2] = "一", [3] = "二", [4] = "三", [5] = "四", [6] = "五", [7] = "六" }

local function cn_year(y)
  local s = tostring(y)
  local out = {}
  for i = 1, #s do
    local d = tonumber(s:sub(i, i))
    out[#out + 1] = CN_DIGIT[d + 1]
  end
  return table.concat(out)
end

local function cn_num(n)
  if n < 10 then return CN_DIGIT[n + 1] end
  if n == 10 then return "十" end
  if n < 20 then return "十" .. CN_DIGIT[n % 10 + 1] end
  local tens = math.floor(n / 10)
  local ones = n % 10
  if ones == 0 then return CN_DIGIT[tens + 1] .. "十" end
  return CN_DIGIT[tens + 1] .. "十" .. CN_DIGIT[ones + 1]
end

local function fmt_date_cn(t)
  return string.format("%d年%d月%d日", t.year, t.month, t.day)
end

local function fmt_date_iso(t)
  return string.format("%04d-%02d-%02d", t.year, t.month, t.day)
end

local function fmt_date_dot(t)
  return string.format("%04d.%02d.%02d", t.year, t.month, t.day)
end

local function fmt_time(t)
  return string.format("%02d:%02d:%02d", t.hour, t.min, t.sec)
end

local function fmt_time_cn(t)
  return string.format("%02d时%02d分%02d秒", t.hour, t.min, t.sec)
end

local templates = {
  dqxq = {
    function(t) return "星期" .. (WEEKDAY[t.wday] or "") end,
    function(t) return fmt_date_cn(t) .. ("星期" .. (WEEKDAY[t.wday] or "")) end,
  },
  dqsj = {
    function(t) return fmt_time_cn(t) end,
    function(t) return fmt_time(t) end,
    function(t) return fmt_date_iso(t) .. " " .. fmt_time(t) end,
    function(t) return fmt_date_cn(t) .. " " .. fmt_time(t) end,
  },
  dqrq = {
    function(t) return fmt_date_dot(t) end,
    function(t) return cn_year(t.year) .. "年" .. cn_num(t.month) .. "月" .. cn_num(t.day) .. "日" end,
    function(t) return fmt_date_iso(t) end,
    function(t) return fmt_date_cn(t) end,
  },
}

local function translator(input, seg, env)
  local list = templates[input]
  if not list then return end
  local t = os.date("*t")
  for _, f in ipairs(list) do
    local text = f(t)
    local cand = Candidate("zrm_datetime", seg.start, seg._end, text, "")
    cand.quality = 1.0000005
    yield(cand)
  end
end

return translator
