-- 动态删词：屏蔽表 %APPDATA%\Rime\zrm_blacklist.txt
-- 每行「输入码<TAB>候选词」，由 WeaselServer 在 Shift+Delete 时写入（用户词典删不掉时）
-- 读取与判断在 zrm_blacklist_store 中共享，后置合成候选的生成器也使用同一份规则。
local store = require("zrm_blacklist_store")

local function filter(input, env)
  store.refresh()
  local ctx = env.engine.context
  local code = (ctx and ctx.input) or ""
  for cand in input:iter() do
    local text = cand.text or ""
    if not store.is_blocked(code, text) then
      yield(cand)
    end
  end
end
return filter
