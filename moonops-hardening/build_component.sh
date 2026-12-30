#!/usr/bin/env bash
# build_component.sh — 一条命令把 MoonBit 项目变成合法的 Golem agent 组件
#
# 用法: bash build_component.sh <项目目录> [world] [core.wasm 相对项目根的路径] [输出目录]
#   默认 world = agent-guest
#   默认 core  = _build/wasm/debug/build/<包名>.wasm（自动探测）
#   默认 out   = /opt/golem/e46out
#
# 顺序（E40 实测，顺序不能倒）:
#   moon build --target wasm
#   → moonbit-preinit 注入 (start $_start)     ← 关键一步，缺它 fn init 不跑
#   → wasm-tools component embed <wit> --world <world>
#   → wasm-tools component new --adapt wasi_snapshot_preview1=<reactor adapter>
#   → wasm-tools validate --features all
set -uo pipefail
# PATH：v3.0 原本直接 `export PATH=<固定串>`，等于把这库钉死在某台机器上（CI 里 moon 在
# ~/.moon/bin、wasm-tools 在 ~/bin，一律找不到）。改成「按需追加」+ 允许 MOONOPS_PATH 完全接管。
for _d in "$HOME/.moon/bin" /root/.moon/bin /opt/node24/bin /opt/wasm-tools "$HOME/bin"; do
  [ -d "$_d" ] || continue
  case ":$PATH:" in *":$_d:"*) ;; *) PATH="$PATH:$_d" ;; esac
done
export PATH="${MOONOPS_PATH:-$PATH}"

PROJ="${1:?用法: build_component.sh <项目目录> [world] [core.wasm] [outdir]}"
WORLD="${2:-agent-guest}"
CORE_REL="${3:-}"
OUT="${4:-${TMPDIR:-/tmp}/moonops-out}"
# 三处路径都允许用环境变量顶掉，且给出多候选探测（不同布局下都能跑起来）
_pick() {  # _pick <环境变量名> <候选...>
  local _v="${!1:-}"; shift
  [ -n "$_v" ] && { echo "$_v"; return; }
  for _c in "$@"; do [ -f "$_c" ] && { readlink -f "$_c"; return; }; done
  echo ""
}
_LIBDIR="$(dirname "$(readlink -f "$0")")"
ADAPTER="$(_pick MOONOPS_WASI_ADAPTER \
  /opt/wasi/wasi_snapshot_preview1.reactor.wasm \
  "$_LIBDIR/wasi/wasi_snapshot_preview1.reactor.wasm")"
PREINIT="$(_pick MOONOPS_PREINIT \
  "$_LIBDIR/../tools/moonbit-preinit/moonbit_preinit.py" \
  "$_LIBDIR/moonbit_preinit.py" \
  "$_LIBDIR/../moonbit-preinit/moonbit_preinit.py")"

PROJ="${PROJ%/}"
mkdir -p "$OUT"

echo "== 1) moon build =="
cd "$PROJ" || exit 1
moon build --target wasm 2>&1 | tail -3
BUILD_RC=${PIPESTATUS[0]}

# 探测 core wasm
if [ -z "$CORE_REL" ]; then
  CORE_REL="$(find _build/wasm -name '*.wasm' -type f 2>/dev/null | grep -v '\.mooncakes' | head -1)"
fi
CORE="$PROJ/$CORE_REL"
[ -f "$CORE" ] || { echo "FAIL: core wasm 不存在: $CORE"; exit 2; }
echo "core = $CORE ($(stat -c%s "$CORE") B)"

WIT="$PROJ/.mooncakes/golemcloud/golem_sdk/wit"
[ -d "$WIT" ] || { echo "FAIL: 没有 SDK wit 目录: $WIT"; exit 2; }

echo "== 2) 注入 start 段（moonbit-preinit）=="
[ -f "$PREINIT" ] || { echo "FAIL: 找不到 $PREINIT"; exit 2; }
python3 "$PREINIT" "$CORE"
echo "-- 核对 --"
# 注意：这里必须先把 print 落到文件再 grep。
# 「wasm-tools print | grep -m1」在 set -o pipefail 下会因 grep 提前退出、
# 上游收到 SIGPIPE（141）而被判成失败——E47 的构建档第一次就是被这个假阴拦住的。
wasm-tools print "$CORE" > "$OUT/core.print.wat" 2>/dev/null || true
grep -m1 '^  (start' "$OUT/core.print.wat" || { echo "FAIL: 注入后仍无 start 段"; exit 3; }

echo "== 3) component embed（world=$WORLD）=="
wasm-tools component embed "$WIT" "$CORE" --world "$WORLD" --encoding utf16 -o "$OUT/embed.wasm" 2>&1 | tail -2
EMBED_RC=${PIPESTATUS[0]}

echo "== 4) component new（reactor 适配）=="
[ -f "$ADAPTER" ] || { echo "FAIL: 找不到 reactor 适配器（可用 MOONOPS_WASI_ADAPTER 指定）: ${ADAPTER:-<空>}"; exit 2; }
echo "adapter = $ADAPTER"
wasm-tools component new "$OUT/embed.wasm" \
  --adapt "wasi_snapshot_preview1=$ADAPTER" -o "$OUT/component.wasm" 2>&1 | tail -3
NEW_RC=${PIPESTATUS[0]}

echo "== 5) validate =="
wasm-tools validate --features all "$OUT/component.wasm"; VAL_RC=$?

echo
echo "== 汇总 =="
echo "build_rc=$BUILD_RC embed_rc=$EMBED_RC new_rc=$NEW_RC validate_rc=$VAL_RC"
[ -f "$OUT/component.wasm" ] && echo "component=$(stat -c%s "$OUT/component.wasm") B sha16=$(sha256sum "$OUT/component.wasm" | cut -c1-16)"
[ "$VAL_RC" -eq 0 ] || { echo "FAIL: 产物不合法"; exit 1; }
echo "OK -> $OUT/component.wasm"
