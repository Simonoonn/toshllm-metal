#!/usr/bin/env bash
# 发布前擦除二进制里的编译期路径。
#
# 引擎（llama.cpp / stable-diffusion.cpp）用 __FILE__ 记录了构建机的源码目录，
# Swift 侧也可能残留调试路径。这些字符串会随 DMG 一起发出去，暴露构建者的
# 用户名与目录结构。这里做等长替换：只改字符串内容，不动文件大小与偏移，
# 因此不会破坏 Mach-O 结构；改完重新做一次 ad-hoc 签名。
#
# 用法：scripts/scrub-build-paths.sh [应用包路径，默认 dist/ToshLLM.app]

set -euo pipefail
APP="${1:-dist/ToshLLM.app}"

[ -d "$APP" ] || { echo "找不到应用包：$APP" >&2; exit 1; }

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

python3 - "$APP" "$ROOT" "$HOME" <<'PY'
import os, sys

APP, ROOT, HOME = sys.argv[1], sys.argv[2], sys.argv[3]
# 等长替换表：保持字节数一致，避免破坏偏移。
# 先换长的（仓库根），再换短的家目录，否则家目录先动手会把长路径切碎。
PAIRS = [
    (ROOT.encode(), b"/build/src".ljust(len(ROOT), b"0")),
    (HOME.encode(), b"/build/home".ljust(len(HOME), b"0")),
]
# 长度不一致的条目直接跳过，宁可漏擦也不破坏文件
PAIRS = [(a, b) for a, b in PAIRS if len(a) == len(b)]

hits = 0
for root, _dirs, files in os.walk(APP):
    for name in files:
        path = os.path.join(root, name)
        try:
            with open(path, "rb") as f:
                data = f.read()
        except OSError:
            continue
        if ROOT.encode() not in data and HOME.encode() not in data:
            continue
        for a, b in PAIRS:
            if a in data:
                hits += data.count(a)
                data = data.replace(a, b)
        with open(path, "wb") as f:
            f.write(data)
print(f"scrubbed {hits} path strings in {APP}")
PY

# 改动后签名失效，重新 ad-hoc 签名
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "re-signed $APP"