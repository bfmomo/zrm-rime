-- Tab 首末辅助码处理器（位于 speller 之前；2026-12-27 周志农建议：小撇恢复选第三候选，辅助码改 Tab）。
--   打完词码（≥2 个小写字母）按 Tab 进入辅助码状态：第1、2个字母只更新 state.suffix
--   并刷新候选（形态码见 zrm_word_shape.lua），不进入 ctx.input；
--   BackSpace 逐位删除辅助码；Esc 或再按 Tab 退出；输满两位后再按第三个字母，
--   提交当前筛选出的首词，清空状态并把这一字母交回 speller 成为后续新词的第一个编码。
--   Tab 状态下逗号/句号是移动编码光标（左/右一位）；直接输入逗号/句号则由 punctuator
--   把当前缓冲内容和标点一起上屏（schema 已不再把 , . 绑成 Left/Right）。
-- 状态只存在内存（zrm_word_shape_state.lua），不写入用户词库。
local state = require("zrm_word_shape_state")
local kAccepted, kNoop = 1, 2

local function reset()
    state.active, state.base, state.suffix = false, "", ""
end

local function is_letter(repr)
    return #repr == 1 and repr >= "a" and repr <= "z"
end

local function processor(key_event, env)
    if key_event:release() or key_event:ctrl() or key_event:alt() then return kNoop end
    local ctx = env.engine.context
    local input = ctx.input or ""
    local repr = key_event:repr()

    -- 状态只属于仍处于“同一词码”的组字；提交/Esc/焦点变化后自动失效。
    if state.active and input ~= state.base then reset() end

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
        reset()
        ctx:refresh_non_confirmed_composition()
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
        if #state.suffix < 2 then
            state.suffix = state.suffix .. repr
            ctx:refresh_non_confirmed_composition()
            return kAccepted
        end
        -- 已输满两个辅助码；第三字母表示下一词编码。先提交已选首词，再放行本键。
        local cand = ctx:get_selected_candidate()
        if cand then
            env.engine:commit_text(cand.text)
            ctx:clear()
            reset()
            return kNoop
        end
        reset()
    end
    return kNoop
end

-- 选中候选后退出 Tab 辅助码状态（否则造词/切码里选完一字后旧 suffix 会继续过滤后面的码）。
local select_conn = nil
local function init(env)
    select_conn = env.engine.context.select_notifier:connect(function(ctx) reset(); ctx:refresh_non_confirmed_composition() end)
end
local function fini(env)
    if select_conn then select_conn:disconnect(); select_conn = nil end
end
return { init = init, fini = fini, func = processor }
