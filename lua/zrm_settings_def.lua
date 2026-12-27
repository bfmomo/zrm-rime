-- 可切换开关定义：菜单展示 / 处理器切换 / 状态条共用
-- 2026-12-27：原「字优先/调频优先」与「四码单字/词语优先」两项合并为三态字/词语/调频优先，默认调频优先。
return {
  { name = "word_first", label = "排序", states = { "字优先", "词语优先", "调频优先" },
    group = { "word_first", "four_phrase_first", "freq_first" } },
  { name = "charset_trad", label = "字符集·繁简", off = "简", on = "简繁" },
  { name = "simplification", label = "输出简繁", off = "简体", on = "繁体" },
}
