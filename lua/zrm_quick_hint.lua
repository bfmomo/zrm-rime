-- 第 2 候选显示快选 ;，第 3 候选显示快选 '（2026-12-27 按原自然码规则：小撇恢复选第三位）。
-- 辅助码已改用 Tab 触发（zrm_word_shape_processor），不再占用小撇。
local function filter(input, env)
  local i = 0
  for cand in input:iter() do
    i = i + 1
    if (i == 2 or i == 3) and cand.type ~= "settings" then
      local key = i == 2 and ";" or "'"
      local cm = cand.comment or ""
      local newcm = (cm ~= "" and (cm .. " ") or "") .. key
      yield(ShadowCandidate(cand, cand.type, cand.text, newcm, cand.preedit))
    else
      yield(cand)
    end
  end
end
return filter
