-- 设置菜单候选：settings_menu 开启时列出各开关当前值
-- 2027-01-01：「排序」两态：词优先（默认）/字优先；仅4码生效，优先项后按调频。
local def = require("zrm_settings_def")

local function current_state(it, ctx)
  local idx = 1
  for i, name in ipairs(it.group or {}) do
    if ctx:get_option(name) then idx = i; break end
  end
  return idx, it.states[idx]
end

local function translator(input, seg, env)
  local ctx = env.engine.context
  if not ctx:get_option("settings_menu") then return end
  for i, it in ipairs(def) do
    local text
    if it.states then
      local idx, cur = current_state(it, ctx)
      local next = it.states[(idx % #it.states) + 1]
      text = string.format("%d  %s：%s → %s", i, it.label, cur, next)
    else
      local cur = ctx:get_option(it.name) and it.on or it.off
      text = string.format("%d  %s：%s", i, it.label, cur)
    end
    yield(Candidate("settings", seg.start, seg._end, text, "(按数字切换)"))
  end
end
return translator
