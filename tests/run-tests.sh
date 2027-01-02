#!/usr/bin/env bash
set -euo pipefail
# zrm-rime mira 测试入口（WSL / Linux）。
# 用法: MIRA=/path/to/mira-rime1.13.1-lua5.4 bash tests/run-tests.sh
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
MIRA=${MIRA:-mira}
CACHE=${MIRA_CACHE:-$ROOT/tests/.cache}
# 2026-12-31：统一使用仓库内固定的 MIRA 构建并校验 SHA-256；上游 latest 为可变构建，
# 2026-12-31 22:07 更新后候选顺序与旧断言不同，导致 CI 失稳。
PINNED_MIRA="$ROOT/.github/mira/mira-rime1.13.1-lua5.4"
if [ -f "$PINNED_MIRA" ]; then
  chmod +x "$PINNED_MIRA" 2>/dev/null || true
  echo "ff5ec014d031475a8bd7f83250c3c408dfd07ea294f3133caa3c2ed4617439af  $PINNED_MIRA" | sha256sum -c - >/dev/null
  MIRA="$PINNED_MIRA"
fi
# Upstream mira's mutable "latest" asset was rebuilt against GLIBC_2.44 on
# 2026-12-23, which cannot start on ubuntu-24.04 (glibc 2.39). If the supplied
# binary cannot execute, fall back to the immutable v0.3.0 build (GLIBC<=2.38).
if ! "$MIRA" --version >/dev/null 2>&1; then
  FALLBACK="${TMPDIR:-/tmp}/zrm-mira-v0.3.0"
  if [ ! -x "$FALLBACK" ]; then
    curl -fsSL -o "$FALLBACK" https://github.com/rimeinn/mira/releases/download/v0.3.0/mira-linux-x86_64
    echo "3bd4f697941aa3a505e39affeaa7acc67aa1eb2e59d31116ce2169670b8b30d6  $FALLBACK" | sha256sum -c -
    chmod +x "$FALLBACK"
  fi
  MIRA="$FALLBACK"
fi
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
# 用符号链接拼出一个临时 source_dir：仓库运行文件 + fixture/default.yaml
for f in "$ROOT"/*.yaml "$ROOT"/*.txt "$ROOT"/*.lua "$ROOT"/*.gram; do
  [ -e "$f" ] || continue
  case "$(basename "$f")" in *.custom.yaml) continue;; esac  # default.custom.yaml would override our fixture schema_list
  ln -s "$f" "$TMP/$(basename "$f")"
done
ln -s "$ROOT/lua" "$TMP/lua"
if [ -d /usr/share/opencc ]; then ln -s /usr/share/opencc "$TMP/opencc"; fi
mkdir -p "$TMP/tests"
cp "$ROOT"/tests/*.test.yaml "$TMP/tests/"
cp "$ROOT/tests/fixture/default.yaml" "$TMP/default.yaml"
cd "$TMP"
if [ "$#" -eq 0 ]; then set -- tests/*.test.yaml; fi
rc=0
for spec in "$@"; do
  echo "=== $spec ==="
  # 2027-01-01：删词回归需要真实的 APPDATA/Rime/zrm_blacklist.txt 与三字词 sanzi 夹具。
  # 只对 zrm_blacklist.test.yaml 注入，其他 spec 保持原环境；夹具用完全部清理。
  unset APPDATA
  case "$(basename "$spec")" in
    zrm_blacklist*.test.yaml)
      cp "$ROOT/tests/fixture/blacklist/zrm_sanzi_initials.txt" "$TMP/zrm_sanzi_initials.txt"
      APPDATA="$ROOT/tests/fixture/blacklist" "$MIRA" -C "$CACHE" "$spec" || rc=1
      rm -f "$TMP/zrm_sanzi_initials.txt"
      ;;
    *)
      "$MIRA" -C "$CACHE" "$spec" || rc=1
      ;;
  esac
done
exit "$rc"
