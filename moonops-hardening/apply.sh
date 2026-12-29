#!/usr/bin/env bash
# apply.sh — 给任意 MoonBit+Golem 项目打「缺 preinit 就大声报错」补丁（幂等）
#
# 用法:  bash apply.sh <项目目录> [--restore]
# 作用:  项目 .mooncakes 里的 golem_sdk 的 discover_agent_types 现在是
#           match handlers.val { Some(h) => ..., None => Ok([]) }
#         —— 缺 preinit 时静默返回空数组，运行期只看到 agentTypes=0，查不出原因（E39/E40）。
#        本脚本把它改成:
#           None => abort("golem_sdk: fn init did not run — 先跑 moonbit-preinit 再 componentize")
#        这样缺 preinit 时**构建/抽取阶段立刻炸**，错误信息直接指向修法。
#        备份写在 stub.mbt.moonopsbak，--restore 可还原。
set -uo pipefail

PROJ="${1:-}"
MODE="${2:-apply}"
[ -n "$PROJ" ] || { echo "用法: bash apply.sh <项目目录> [--restore]"; exit 64; }
PROJ="${PROJ%/}"

find_sdk() {
  # moon 的依赖目录可能叫 .mooncakes 也可能在 ~/.moon/registry 解压区，这里按常见位置找
  local cand
  for cand in "$PROJ/.mooncakes/golemcloud/golem_sdk" "$PROJ/.mooncakes/golem_sdk"; do
    [ -d "$cand" ] && { echo "$cand"; return 0; }
  done
  find "$PROJ" -maxdepth 4 -type d -name golem_sdk -path '*.mooncakes*' 2>/dev/null | head -1
}

SDK="$(find_sdk)"
[ -n "${SDK:-}" ] || { echo "FAIL: 找不到 $PROJ 下的 golem_sdk（先跑一次 moon check / moon build 让它下载依赖）"; exit 2; }
STUB="$SDK/gen/interface/golem/agent/guest/stub.mbt"
[ -f "$STUB" ] || { echo "FAIL: 没有 $STUB（SDK 版本结构不同？）"; exit 2; }

echo "sdk  = $SDK"
echo "stub = $STUB ($(wc -c <"$STUB") B)"

if [ "$MODE" = "--restore" ]; then
  [ -f "$STUB.moonopsbak" ] || { echo "FAIL: 没有备份 $STUB.moonopsbak"; exit 3; }
  cp "$STUB.moonopsbak" "$STUB"
  echo "restored: $(sha256sum "$STUB" | cut -c1-16)"
  exit 0
fi

python3 - "$STUB" <<'PY'
import pathlib, shutil, sys

p = pathlib.Path(sys.argv[1])
src = p.read_text(encoding='utf-8')

NEW = 'None => abort("golem_sdk: fn init did not run — 先跑 moonbit-preinit 再 componentize")'
OLD = 'None => Ok([])'

if NEW in src:
    print("patch: 已经是打过补丁的状态，跳过")
    raise SystemExit(0)
if src.count(OLD) != 1:
    print(f"patch: 期望恰好 1 处 'None => Ok([])'，实际 {src.count(OLD)} 处 —— 不动它，人工看")
    raise SystemExit(3)

bak = p.with_suffix(p.suffix + '.moonopsbak')
if not bak.exists():
    shutil.copy2(p, bak)
    print(f"backup: {bak.name} ({bak.stat().st_size} B)")
else:
    print(f"backup: 已存在 {bak.name}，保留最早那份")

p.write_text(src.replace(OLD, NEW), encoding='utf-8')
print("patch: None 分支 → 显式 abort（缺 preinit 时立刻可见）")
PY
rc=$?
echo "stub 现在: $(sha256sum "$STUB" | cut -c1-16)"
echo "下一步: bash build_component.sh $PROJ <world> <core.wasm 相对路径>"
exit $rc
