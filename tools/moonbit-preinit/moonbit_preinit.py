#!/usr/bin/env python3
"""moonbit_preinit — 给 MoonBit 的 core wasm 注入 start 段，让 fn init 链在组件实例化时执行。

背景（E40 实测）：MoonBit 产出的 core wasm 只有 `_start` 这个**导出函数**，没有 start 段；
组件化后没有人调用它，于是 `fn init`（注册表 + 导出 handler 接线）整体不执行，
Golem 抽取器调 discover 时拿到 handlers=None → 静默返回 [] → agentTypes=0。

做法：wasm-tools print → 在模块级插入 `(start $_start)` → wasm-tools parse 回二进制。
`_start` 自带幂等守卫（global 198），重复实例化安全。

用法：moonbit_preinit.py <core.wasm> [--undo]
返回码 0 = 成功（或本来就已有 start 段）。
"""
import subprocess
import sys
import pathlib

START_LINE = "  (start $_start)"


def wt(*args, stdin=None):
    return subprocess.run(["wasm-tools", *args], input=stdin,
                          capture_output=True, check=False)


def main() -> int:
    if len(sys.argv) < 2:
        print("usage: moonbit_preinit.py <core.wasm>")
        return 2
    p = pathlib.Path(sys.argv[1])
    if not p.exists():
        print(f"missing {p}")
        return 2

    r = wt("print", str(p))
    if r.returncode != 0:
        print("print failed:", r.stderr.decode()[:300])
        return 1
    text = r.stdout.decode()

    if "(start " in text:
        print("already has start section, skip")
        return 0
    if "(export \"_start\"" not in text:
        print("no _start export, skip")
        return 1

    lines = text.splitlines(keepends=True)
    out, done = [], False
    for line in lines:
        out.append(line)
        # 插在 module 之前的第一行之后，保证是模块级字段
        if not done and line.startswith("(module"):
            out.append(START_LINE + "\n")
            done = True
    if not done:
        print("cannot locate (module ... header")
        return 1
    patched = "".join(out)

    q = wt("parse", "-", stdin=patched.encode())
    if q.returncode != 0:
        print("parse failed:", q.stderr.decode()[:400])
        return 1
    p.write_bytes(q.stdout)

    v = wt("validate", "--features", "all", str(p))
    print("injected start; size=%d validate_rc=%d" % (p.stat().st_size, v.returncode))
    return 0 if v.returncode == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
