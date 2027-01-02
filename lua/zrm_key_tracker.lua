-- 2027-01-01：记录上一按键的原始 repr，供 zrm_no_initials 判断“翻页自动切码”是否由 ] 触发。
-- key_binder 会把 ] 和 = 都映射成 Page_Down，必须在 key_binder 之前看原始键。
local state = require("zrm_word_shape_state")
local kNoop = 2
local function processor(key_event, env)
  if key_event:release() then return kNoop end
  local ctx = env.engine.context
  if not ctx or (ctx.input or "") == "" then state.page_key = nil; return kNoop end
  local repr = key_event:repr()
  -- key_binder 会把 ] / = 再合成一个 Page_Down(Next)；合成的 Next 不覆盖原键。
  if repr == "Next" or repr == "Prior" then return kNoop end
  state.page_key = repr
  return kNoop
end
return { func = processor }