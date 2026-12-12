#!/bin/bash
# Replays the local commits on top of a fresh upstream and tells you, before touching
# anything, whether that replay will conflict.
#
#   ./scripts/sync-upstream.sh --check    # fetch + dry-run, changes nothing
#   ./scripts/sync-upstream.sh            # fetch + rebase + build + test
#
# Local work lives as "local: ..." commits above origin/main and is documented in
# docs/local-changes.md, so a conflict is resolved by reading that file, not by guessing.
# Every run leaves a patch series in backups/local-<stamp>/ that can be replayed with
# `git am` even if the rebase is thrown away.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

CHECK=0
[ "${1:-}" = "--check" ] && CHECK=1

# rerere 把一次冲突的解法记下来，同一个冲突下次自动套用；本地同步最容易反复撞
# 同样的几处（VideoGen/VideoGenTab/zh.json），所以这里是默认打开而不是可选。
git config rerere.enabled true
git config rerere.autoupdate true

git fetch origin --prune --quiet || { echo "fetch failed"; exit 1; }
UPSTREAM=origin/main
BEHIND=$(git rev-list --count "$UPSTREAM"..HEAD)
AHEAD=$(git rev-list --count HEAD.."$UPSTREAM")

if [ "$AHEAD" -eq 0 ]; then
    echo "已是最新：本地领先 $BEHIND 个提交，上游没有新提交。"
    exit 0
fi
echo "上游新增 $AHEAD 个提交，本地 $BEHIND 个 local 提交要重放。"

# Dry run: merge-tree builds the merged tree in memory and reports conflicts without
# touching the worktree or the index.
if [ "$CHECK" -eq 1 ]; then
    OUT=$(git merge-tree --write-tree --name-only "$UPSTREAM" HEAD 2>&1)
    if [ $? -eq 0 ]; then
        echo "预演通过：$BEHIND 个本地提交可以干净地叠到上游。"
        exit 0
    fi
    echo "预演发现冲突，同步时需要手工解决："
    echo "$OUT" | sed -n '/CONFLICT/,$p' | head -40
    exit 2
fi

STAMP=$(date +%Y%m%d-%H%M)
BACKUP="backups/local-$STAMP"
mkdir -p "$BACKUP"
git format-patch --quiet -o "$BACKUP" "$UPSTREAM"..HEAD
git tag -f "backup/pre-sync-$STAMP" HEAD >/dev/null
echo "备份：${BACKUP}（$(ls "$BACKUP" | wc -l | tr -d ' ') 个 patch）+ tag backup/pre-sync-$STAMP"

if ! git rebase --autostash "$UPSTREAM"; then
    git rebase --abort 2>/dev/null
    echo
    echo "冲突，已回滚到同步前的状态。"
    echo "手工步骤：git rebase $UPSTREAM → 按 docs/local-changes.md 解决 → swift build"
    echo "下次同一处冲突会由 rerere 自动套用这次的解法。"
    echo "备份 patch：$BACKUP"
    exit 3
fi

echo "重放完成，开始验证。"
if ! swift build; then
    echo "构建失败。回滚：git reset --hard backup/pre-sync-$STAMP"
    exit 4
fi
if ! ./scripts/test.sh; then
    echo "测试失败。回滚：git reset --hard backup/pre-sync-$STAMP"
    exit 5
fi

echo
echo "同步完成：本地 $(git rev-list --count "$UPSTREAM"..HEAD) 个提交，构建与测试都通过。"
echo "下一步：TOSH_NO_BUMP=1 ./make-app.sh，再 rsync 到 /Applications。"
