# zrm-rime mira 自动测试

用 [rimeinn/mira](https://github.com/rimeinn/mira) 在 Rime 引擎层（schema / Lua / 词表）跑回归。

## 运行（WSL / Linux）

1. 下载 mira（wsl 或 Linux 上，选 librime 1.13.1 + Lua 5.4 版）：

```bash
curl -fsSL -o ~/bin/mira-rime1.13.1-lua5.4 \
  https://github.com/rimeinn/mira/releases/download/latest/mira-rime1.13.1-lua5.4
chmod +x ~/bin/mira-rime1.13.1-lua5.4
```

2. 在仓库根目录：

```bash
MIRA=~/bin/mira-rime1.13.1-lua5.4 bash tests/run-tests.sh
```

也可用 `MIRA_CACHE=...` 指定缓存目录（默认 `tests/.cache`）。

## 文件

- `zrm-rime.test.yaml` —— 完整词典方案的回归（26 个一级简码 + 形码/整句冒烟）
- `zrm-rime_lite.test.yaml` —— 精简词典方案的同款回归
- 2026-12-31 起两套方案还覆盖一级简码新值（`e/q/s`）、静态符号（`odh/osx/osesx/odz/otg/ooy`）与动态日期时间（`dqrq/dqxq/dqsj`）；二级简码维持原有范围回归。
- 长句全双拼与缓冲行点改（2026-12-31 晚）：48 码 `woviuibuxigryigerfuabisidedvveubjihodmnkjdhwluru` 首候选“我只是不习惯一个人傻逼似的对着手机和电脑讲话录入”；`hwyilqtilixtdeboui`→“华裔流体力学的博士”；`keyiuiuiuvujuurufa`→“可以事实水杉输入法”。用 MIRA 模拟 TSF 点击协议（`{Control+Alt+z}`+两位字符序号；`{Control+Alt+y}`+页内序号）覆盖：点“和”列 和/或…、点“似的”列 似的/死的…、按数字/鼠标点只改缓冲不上屏、空格提交修改后的整句（完整/精简均有断言）。奇数长末码简码见 `hlmzy/vshwm/veyhyekeyib`。
- `tests/run-tests.sh` 固定优先使用仓库内 `.github/mira/mira-rime1.13.1-lua5.4`（SHA-256 `ff5ec014d031475a8bd7f83250c3c408dfd07ea294f3133caa3c2ed4617439af`）并校验哈希；上游 `latest` 为可变构建，2026-12-31 更新后候选顺序与旧断言不同，不再用于 CI。
- 2027-01-01 同版本修订：新增 `/`→“、”、`de/`→“的、”、`de,`→“的，”、`de.`→“的。” 断言（取代已取消的万灵药加词测试）；新增精简词典缺词/选中前缀后剩余码整句兜底断言（`quxcwjlyykjwci`、`quxcwjlyykjwci3`、`wjlyyk`）。
- `fixture/default.yaml` —— 测试夹具用最小 `default.yaml`（schema_list + recognizer）。发布 dist 里没有 default.yaml（只有 default.custom.yaml）；mira 需要它在 source_dir 里，所以 runner 会把夹具拼进临时目录。

## 注意

- mira 测试只覆盖 Rime 引擎层。TSF 菜单、自动更新、安装器等仍要手工/其他脚本验证。
- 一批 tests 共享一个 userdb，可能有顺序副作用；需要调频记忆的用例请单独 deploy 或用 patch 隔离。
- 不要提交 `tests/.cache`。
- 2027-01-01：新增 deploy 组 `aux_polyphone`（full/lite 各 6 条）：多音字“奇”主码 jidk（ji）、词库次码 qidk（qi），单字 `qi{Tab}dk` 与造词选完崔淑剩 `qi` 的 `{Tab}dk` 都应出“奇”；`cvuuqi2{Page_Down}{Page_Down}1{Tab}dk1` 上屏“崔淑奇”；同类“熟”（ubdu/uudu）与“淑”同码都出现（只断言在场，顺序随词频/用户词库变化）。固定 MIRA 合计 **387 PASS / 0 FAIL**（rules 1 + full 183 + lite 203）。
