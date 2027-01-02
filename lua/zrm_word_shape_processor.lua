-- Tab 编码编辑态（2027-01-02 按用户要求重做）：
--   只按一次 Tab 进入编码编辑态；此后插入的字母都是形码（suffix），只筛选当前
--   活动段候选，不写入 ctx.input，因此不会被当成双拼码重新切分/乱序。
--   BackSpace 删除形码；逗号/句号在编码间移动光标；Esc 取消；Tab 已进入后不重复切换。
--   造词时选中中间字不清状态（只清空 suffix 并更新 base），整词最终上屏后才退出。
-- 状态只存在内存（zrm_word_shape_state.lua），不写入用户词库。
local state = require("zrm_word_shape_state")
local kAccepted, kNoop = 1, 2

local function reset()
    state.active, state.base, state.suffix = false, "", ""
end

local function sync_base(input)
    if state.active and state.base ~= input then
        state.base = input
        state.suffix = ""
    end
end

local function is_letter(repr)
    return #repr == 1 and repr >= "a" and repr <= "z"
end

local function processor(key_event, env)
    if key_event:release() or key_event:ctrl() or key_event:alt() then return kNoop end
    local ctx = env.engine.context
    local input = ctx.input or ""
    local repr = key_event:repr()

    -- 状态只属于仍在组字中的编码；整词提交后 input 为空才退出。
    if state.active and input == "" then reset() end
    sync_base(input)

    if not state.active then
        -- 词码后按 Tab：进入辅助码状态（不再是 ctx.input 的一部分）。
        if repr == "Tab" and string.match(input, "^[a-z][a-z]+$") then
            state.active, state.base, state.suffix = true, input, ""
            ctx:refresh_non_confirmed_composition()
            return kAccepted
        end
        return kNoop
    end

    if repr == "Escape" then reset(); return kNoop end
    if repr == "Tab" then
        -- 编码编辑态由词语最终上屏/取消退出；再按 Tab 不切换、不退出。
        return kAccepted
    end
    -- Tab 状态下 , . 才移动编码位置（左右一位）；平时 , . 是标点。
    if repr == "comma" or repr == "period" then
        local caret = ctx.caret_pos or #input
        if repr == "comma" then
            if caret > 0 then ctx.caret_pos = caret - 1 end
        else
            if caret < #input then ctx.caret_pos = caret + 1 end
        end
        return kAccepted
    end
    if repr == "BackSpace" then
        if #state.suffix > 0 then
            state.suffix = state.suffix:sub(1, -2)
            ctx:refresh_non_confirmed_composition()
            return kAccepted
        end
        reset()
        return kNoop
    end
    if is_letter(repr) then
        -- 编码编辑态内输入的字母一律作为形码，不进入 ctx.input，避免被当成双拼码。
        state.suffix = state.suffix .. repr
        ctx:refresh_non_confirmed_composition()
        return kAccepted
    end
    return kNoop
end

-- 选中候选后退出 Tab 辅助码状态（否则造词/切码里选完一字后旧 suffix 会继续过滤后面的码）。
local select_conn = nil
local commit_conn = nil
local function init(env)
    select_conn = env.engine.context.select_notifier:connect(function(ctx)
        if state.active then
            state.base = ctx.input or ""
            state.suffix = ""
            if state.base == "" then reset() end
            ctx:refresh_non_confirmed_composition()
        end
    end)
    commit_conn = env.engine.context.commit_notifier:connect(function(ctx)
        reset()
    end)
end
local function fini(env)
    if select_conn then select_conn:disconnect(); select_conn = nil end
    if commit_conn then commit_conn:disconnect(); commit_conn = nil end
end
return { init = init, fini = fini, func = processor }
