# moonbit-preinit：让 MoonBit 组件的 `fn init` 在 Golem 里真的执行

一个构建期小步骤，解决「MoonBit agent 组件能部署、但 Golem 抽不到 Agent 类型、invoke 报
*No deployed agent type constructors are available*」的问题。

## 问题（一句话）

MoonBit 编出来的 core wasm **只有 `_start` 这个导出函数，没有 start 段**。
WASI reactor 适配 + `wasm-tools component new` 之后，没有人调用 `_start`，于是
`fn init`（注册 `CounterAgent` 这类类型 + 把 handler 装进 `@agentGuest.handlers`）**整体不执行**。
Golem 抽取器调 `golem:agent/guest#discover-agent-types` 时读到 `handlers = None`，
而 SDK 的 stub 这一分支是 `None => Ok([])` —— 于是**静默返回空数组、不报错**，metadata 里
`agentTypes = []`。

判别实验（把 stub 的 `None` 分支改成 `abort`）拿到的栈：

```
E40: handlers not installed -> fn init did not run
  error: error while executing at wasm backtrace:
  0: ... gen9interface5golem5agent5guest22discover__agent__types
  1: ... gen9interface5golem5agent5guest28wasmExportDiscoverAgentTypes
  2: ... gen28wasmExportDiscoverAgentTypes
         (golem:agent/guest@2.0.0#discover-agent-types)
```

## 修法

在 `moon build` 与 `component embed` 之间加一步：给 core wasm 注入 `(start $_start)`。
`_start` 自身带幂等守卫（`global.get 198` / `unreachable`），重复实例化安全。

```bash
python3 moonbit_preinit.py <appRootDir>/_build/wasm/debug/build/<pkg>.wasm
```

接进 app manifest 的 componentTemplate（放在 `moon build` 之后、`component embed` 之前）：

```yaml
componentTemplates:
  moonbit:
    guestLanguage: moonbit
    presets:
      debug:
        build:
        - command: moon build --target wasm
        - command: python3 /opt/moonops/moonbit_preinit.py "{{ appRootDir }}/_build/wasm/debug/build/<pkg>.wasm"
        - command: wasm-tools component embed ".mooncakes/golemcloud/golem_sdk/wit" ...
```

## 实测结果（Golem 1.6.0-rc2，本机 local server，官方 moonbit 模板、源码未改）

| 项目 | 注入前 | 注入后 |
| --- | --- | --- |
| core wasm start 段 | 0 | 1 |
| core wasm 大小 | 743,917 B | 665,761 B（print→parse 丢 name/custom 段） |
| `wasm-tools validate` | 0 | 0 |
| component 大小 | — | 744,906 B |
| `component get -F json` agentTypes | 0 | **1**（`CounterAgent` / `moonbit` / `get_value,increment`） |
| `agent-type list` | 0 行 | **1 行** |
| `agent invoke increment` | 拒绝 | 0→1→2，`value` = 2（状态持久） |

干净臂：清掉所有生成物改动（`golem_sdk_tools` 原版输出，`discover` 仍是
`ensure_registered(); @agentExports.discover_agent_types()`），只留这一步，结果相同。

## 注意事项 / 坑

1. 同一个 app 里**多个组件**定义同一个 `AgentType` → 部署被拒：
   `Wrapper agent type name X is defined by multiple components`。
2. 从 manifest 里删组件 → `COMPONENT_IN_USE`（被部署快照引用），删不掉；验证请新建 app。
3. 组件名 ≠ moon 包名时，模板里的 `moonbitBuildPackagePath` 会解析成不存在的 wasm 路径。
4. 这不是「改数据源」能绕过的：`agent-exports/guest.mbt` 的 `initialize` / `invoke` /
   `get_definition` 都依赖 registry 与 instance，两者都在 `fn init` 里写。

## 与上游的关系

真正的根治有两条，二选一（本仓只提供不改 SDK 的构建期补丁）：

- **SDK 侧**：让 `golem:agent/guest` 的导出路径不依赖 `fn init` 期全局状态；
- **CLI 侧**：给 app manifest 增加**通用 wasm 预初始化步骤**（现 schema 只有 JS 专用的
  `injectToPrebuiltQuickjs` / `preinitializeJs` / `preinitializeJsCommand`）。
  TS 模板正是靠 `preinitializeJs`（wizer 预初始化）才工作的。

> 说明：本仓库（`golemcloud/moonbit-sdk` 的 fork）公开分支上的树是 `v0.4.0` 一代
>（`moon.mod.json` / `moon.pkg`，无 `agent-exports` 包），而 CLI 模板实际拉取的是 registry 里的
> `0.6.6`（`moon.mod`，含 `agent-exports` / `minimal-exports`）。两者并不对应，
> 所以本目录提供的是**独立构建步骤**，不依赖该仓库任何源码，升级 SDK 后依然可用。
