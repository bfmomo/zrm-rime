-- 可切换开关定义：菜单展示 / 处理器切换 / 状态条共用
-- 2027-01-01：三态改两态（一个开关 word_first：关=词优先默认，开=字优先）；仅 4 码生效，优先项之后按 Rime 调频原序。
return {
  { name = "word_first", label = "排序", off = "词优先", on = "字优先" },
  { name = "charset_trad", label = "字符集·繁简", off = "简", on = "简繁" },
  { name = "simplification", label = "输出简繁", off = "简体", on = "繁体" },
}
