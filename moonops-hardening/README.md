# moonops-hardening — MoonBit × Golem 的两个「静默缺口」硬化包

这是 `walkzzz/moonbit-sdk`（fork 自 `golemcloud/moonbit-sdk`）上的附加目录，**不修改上游任何源码**，
只提供「让缺口暴露 + 让链路能跑通」的三件工具。证据来自本仓库的 E39 / E40 / E46 实测。

## 要解决的问题（两个真实缺口）

| # | 缺口 | 现象 | 根因（已实测定位） |
| :-- | :--- | :--- | :--- |
| G1 | MoonBit 产出的 core wasm **没有 start 段**，只有 `_start` 这个导出函数 | 组件部署成功，但 `agentTypes=0`、invoke 报 `No deployed agent type constructors` | 组件化之后没人调 `_start`，于是 `fn init`（注册表 + handler 接线）整体不执行（E40） |
| G2 | SDK 的 `discover_agent_types` 在 handler 为空时 **静默 `Ok([])`** | 上一条的表现是「一切正常，就是没类型」，没有任何报错，排查方向完全错 | `stub.mbt` 里 `match handlers.val { Some(h) => ..., None => Ok([]) }`（E39/E40） |

G1 让链路不工作，G2 让 G1 **查不出来**。两个一起修，才不会在「部署成功但调不通」上浪费一天。

## 三件工具

| 文件 | 作用 |
| :--- | :--- |
| `../tools/moonbit-preinit/moonbit_preinit.py` | 在 `moon build` 与 `component embed` 之间给 core wasm 注入 `(start $_start)`（`wasm-tools print` → 插一行 → `parse` 回来），`_start` 自带幂等守卫，重复实例化安全。**修 G1。** |
| `apply.sh <项目目录>` | 给项目 `.mooncakes` 里的 `golem_sdk` 打补丁：`None => Ok([])` → `None => abort("golem_sdk: fn init did not run — 先跑 moonbit-preinit 再 componentize")`。幂等、自动备份（`.moonopsbak`）、`--restore` 可还原。**修 G2。** |
| `build_component.sh <项目> [world] [core.wasm] [out]` | 一条命令走完 `moon build` → preinit → `component embed` → `component new --adapt` → `validate`，任一步失败即退出。 |
| `verify_live.sh <app> <component> [agent 表达式] [方法]` | 部署到本地 Golem，断言 A1 deploy 成功 / A2 `agentTypes>=1` / A3 invoke 有返回值且可累加。 |

## 接入三步

```bash
# 1) 让缺口暴露（对任意 MoonBit agent 项目，一次即可，幂等）
bash apply.sh /path/to/your-agent-app

# 2) 构建（内部已含 preinit 注入，顺序不能倒）
bash build_component.sh /path/to/your-agent-app agent-guest

# 3) 部署并验（需要 golem server 在跑，且带 --system-memory-override）
bash verify_live.sh /path/to/your-agent-app yourapp:moonbit-main 'CounterAgent("probe-1")' increment
```

> 如果你的项目用 `golem deploy`（golem.yaml 模板）走构建，等价做法是把 preinit 插进模板的 build 步：
>
> ```yaml
> - command: moon build --target wasm
>   dir: "{{ appRootDir }}"
> - command: python3 .../moonbit_preinit.py "{{ appRootDir }}/_build/wasm/debug/build/xxx.wasm"
>   dir: "{{ appRootDir }}"
> - command: wasm-tools component embed ...
> ```

## 判据（怎么知道真的修好了）

| 臂 | 期望 | 说明 |
| :--- | :--- | :--- |
| 负臂（只打 G2 补丁、不做 preinit） | 构建或部署阶段**明确报错**，错误信息含 `fn init did not run` | 这就是 G2 的价值：把「静默空数组」变成「指名道姓的失败」 |
| 正臂（G2 补丁 + preinit） | `agentTypes>=1`、`invoke` 返回整数且两次递增 | E40 已在 tpl36 上验证 `agentTypes=1`、`invoke` 0→1→2；E46 在 tpl45 上复验 |

## 边界

- 只处理 **reactor 适配 + 单进程本地 server** 这条路；Golem Cloud 托管环境未验。
- `wasm-tools print → parse` 会丢掉 `name` / custom 段，core wasm 体积会变小（约 743,917 → 664,908 B），行为不受影响。
- 本目录**不是**要给上游直接接受的补丁：上游 master 树（`golem_sdk` 0.4.0/1.4.0）与我们实际依赖的 registry 包（0.6.6）结构不同，所以补丁按「对项目里的依赖副本打」的方式实现，版本无关。
- 建议一并反馈上游：`discover_agent_types` 的静默分支应改为可诊断错误（见 `../ISSUE_...`）。
