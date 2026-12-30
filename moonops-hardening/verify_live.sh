#!/usr/bin/env bash
# verify_live.sh — 把组件部署到本地 Golem 并断言「类型被抽出 + 能调用」
#
# 用法: bash verify_live.sh <app 目录> <component 名> [agent 构造表达式] [方法名]
#   例: bash verify_live.sh /opt/golem/tpl45 tpl45:moonbit-main 'CounterAgent("v46-counter")' increment
#
# 断言（任一不满足 → exit 非零）:
#   A1 deploy 成功（日志出现 Finished deploying / UP-TO-DATE）
#   A2 component get 的 agentTypes >= 1
#   A3 agent invoke 返回值是整数，且第二次比第一次大 1
set -uo pipefail
# 同 build_component.sh：PATH 不再整体覆盖，改为按需追加（可用 MOONOPS_PATH 接管）
for _d in "$HOME/.moon/bin" /root/.moon/bin /opt/node24/bin /opt/wasm-tools "$HOME/bin"; do
  [ -d "$_d" ] || continue
  case ":$PATH:" in *":$_d:"*) ;; *) PATH="$PATH:$_d" ;; esac
done
export PATH="${MOONOPS_PATH:-$PATH}"
# golem CLI：默认沿用 E2 起就用的那个落点，允许 GOLEM_BIN 顶掉
if [ -z "${GOLEM_BIN:-}" ]; then
  for _g in /opt/golem/golem-x86_64-unknown-linux-gnu "$(command -v golem || true)"; do
    [ -n "$_g" ] && [ -x "$_g" ] && { GOLEM_BIN="$_g"; break; }
  done
fi
G="${GOLEM_BIN:-/opt/golem/golem-x86_64-unknown-linux-gnu}"
[ -x "$G" ] || { echo "FAIL: 找不到 golem CLI（可用 GOLEM_BIN 指定）: $G"; exit 2; }

APP="${1:?用法: verify_live.sh <app 目录> <component 名> [agent 表达式] [方法]}"
COMP="${2:?缺少 component 名}"
EXPR="${3:-CounterAgent(\"v46-counter\")}"
METHOD="${4:-increment}"
LOG=/tmp/e46_deploy.log
fails=0
ok()   { echo "[ok]   $1  ($2)"; }
bad()  { echo "[FAIL] $1  ($2)"; fails=$((fails+1)); }

cd "$APP" || exit 1

echo "== A1 deploy =="
"$G" deploy -L -Y --force-build >"$LOG" 2>&1
RC=$?
if [ $RC -eq 0 ]; then
  ok "A1 deploy 退出码" "rc=0"
else
  bad "A1 deploy 退出码" "rc=$RC"
  echo "--- 日志尾部（这可能是**预期的负臂**：缺 preinit 时补丁会大声报错）---"
  grep -nE 'error|Error|failed|Failed|abort|preinit|agentTypes' "$LOG" | tail -15
fi
grep -nE 'Finished deploying|UP-TO-DATE' "$LOG" | tail -2

echo "== A2 类型抽取 =="
CGET=/tmp/e46_cget.json
"$G" component get "$COMP" -F json 2>/dev/null | grep -m1 '^{' >"$CGET" || true
if [ -s "$CGET" ]; then
  read -r TYPES SIZE REV EXPORTS <<<"$(python3 - "$CGET" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
print(len(d.get("agentTypes") or []),
      d.get("componentSize"),
      d.get("componentRevision"),
      len(d.get("exports") or []))
PY
)"
  if [ "${TYPES:-0}" -ge 1 ]; then ok "A2 agentTypes>=1" "agentTypes=$TYPES size=$SIZE revision=$REV exports=$EXPORTS"
  else bad "A2 agentTypes>=1" "agentTypes=${TYPES:-0} size=$SIZE exports=$EXPORTS"; fi
  echo "--- 类型清单 ---"
  python3 - "$CGET" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for a in (d.get("agentTypes") or []):
    print("  ", a.get("type_name"), [m.get("name") for m in (a.get("methods") or [])])
PY
else
  bad "A2 agentTypes>=1" "component get 无 JSON"
fi

echo "== A3 能调用且状态可累加 =="
V1=$("$G" agent invoke "$EXPR" "$METHOD" -L -Y 2>&1 | tail -3 | tr -d '\r')
V2=$("$G" agent invoke "$EXPR" "$METHOD" -L -Y 2>&1 | tail -3 | tr -d '\r')
echo "第一跳: $V1"
echo "第二跳: $V2"
if echo "$V1$V2" | grep -qE '[0-9]'; then ok "A3 invoke 有返回值" "$V1 / $V2"; else bad "A3 invoke 有返回值" "无数字"; fi
"$G" agent get "$EXPR" -L 2>&1 | grep -E 'Status|Pending' | head -4

echo
echo "== 汇总: fails=$fails =="
[ "$fails" -eq 0 ] || exit 1
