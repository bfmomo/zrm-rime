-- Tab 首末辅助码的临时状态（不写入用户词库，也不进入 Rime 原生 ctx.input）。
-- Rime 对“词码'j”这种输入只返回已学过的用户词，会遮住同码其它词典词；
-- 因此辅助码字母由 word_shape_processor 在 speller 之前截获，ctx.input 始终保持词码。
-- 2026-12-27：改由 Tab 进入（按原自然码规则；小撇恢复为选第 3 候选）。
return { active = false, base = "", suffix = "", page_key = nil }
