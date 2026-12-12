#!/bin/zsh
# Publishes the version in VERSION to this fork's own remote.
#
#   ./scripts/publish-fork.sh            # tag + dmg + GitHub release on `local`
#   REMOTE=origin ./scripts/publish-fork.sh
#
# `origin` is upstream (engeldlgado/toshllm); `local` is Simonoonn/toshllm-metal.
# Publishing to origin would 403, which is why this script never defaults there
# the way scripts/release.sh does.
set -euo pipefail
cd "$(dirname "$0")/.."

REMOTE="${REMOTE:-local}"
V="$(<VERSION)"
NOTES="docs/release-notes-$V.md"
DMGNAME="ToshLLM-$V-x86_64.dmg"

[ -f "$NOTES" ] || { echo "missing $NOTES" >&2; exit 1; }
if git rev-parse -q --verify "refs/tags/v$V" >/dev/null; then
    echo "tag v$V already exists — bump VERSION first" >&2
    exit 1
fi

# 1. Stamp the changelog the way scripts/release.sh would.
if grep -q '^## \[Unreleased\]' CHANGELOG.md; then
    sed -i '' "s/^## \[Unreleased\]/## [$V] - $(date +%F)/" CHANGELOG.md
fi
grep -q "^## \[$V\]" CHANGELOG.md || { echo "CHANGELOG.md has no [$V] section" >&2; exit 1; }

# 2. Point the README download line at the file this run is about to build.
sed -i '' -E "s/ToshLLM-[0-9]+\.[0-9]+(\.[0-9]+)?-x86_64\.dmg/ToshLLM-$V-x86_64.dmg/g" README.md

# 3. Tests, app, dmg.
./scripts/test.sh
TOSH_NO_BUMP=1 ./make-app.sh
# 发出去的包里不能带构建机的用户名与目录
./scripts/scrub-build-paths.sh dist/ToshLLM.app
./scripts/make-dmg.sh "$V-x86_64"
[ -f "dist/$DMGNAME" ] || { echo "no dist/$DMGNAME" >&2; exit 1; }

# 4. Commit, tag, push, release.
git add -A
git commit -m "release: $V" || true
git tag -a "v$V" -m "ToshLLM $V"
git push "$REMOTE" main
git push "$REMOTE" "v$V"
gh release create "v$V" "dist/$DMGNAME" --title "ToshLLM $V" --notes-file "$NOTES"

echo "published $V to $REMOTE"