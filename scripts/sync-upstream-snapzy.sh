#!/bin/zsh
# Pull a newer upstream Snapzy into Matter.
#
# Upstream is renamed Snapzy -> Matter with the same rules the fork used, then
# committed on top of the `upstream-renamed` branch, so a normal merge only
# surfaces real conflicts (mostly cloud / Sparkle / onboarding code Matter removed).
#
# Usage: scripts/sync-upstream-snapzy.sh [upstream-ref]   (default: master)
# Then:  git checkout -b sync-snapzy-<version> && git merge upstream-renamed
set -e
REF=${1:-master}
ROOT=$(git rev-parse --show-toplevel)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

git clone -q https://github.com/duongductrong/Snapzy.git "$WORK/upstream"
SHA=$(git -C "$WORK/upstream" rev-parse --short=8 "$REF")
VERSION=$(git -C "$WORK/upstream" describe --tags --abbrev=0 "$REF" 2>/dev/null || echo "$SHA")

git -C "$ROOT" worktree add -q "$WORK/tree" upstream-renamed
cd "$WORK/tree"
git rm -rqf .
git -C "$WORK/upstream" archive "$REF" | tar -x -C .

find . -depth -not -path './.git*' -name '*[Ss]napzy*' | while read p; do
  mv "$p" "$(dirname "$p")/$(basename "$p" | sed -e 's/Snapzy/Matter/g' -e 's/snapzy/matter/g')"
done
grep -rIl --exclude=.git --exclude-dir=.git -e Snapzy -e snapzy -e SNAPZY . | while read f; do
  LC_ALL=C sed -i '' -e 's/com\.trongduong\.snapzy/com.omarmootamri.matter/g' \
    -e 's/Snapzy/Matter/g' -e 's/snapzy/matter/g' -e 's/SNAPZY/MATTER/g' "$f"
done

git add -A
git commit -qm "Upstream Snapzy $SHA ($VERSION), Snapzy->Matter rename applied" || echo "upstream-renamed already at $SHA"
cd "$ROOT"
git worktree remove --force "$WORK/tree"
echo "upstream-renamed now at Snapzy $SHA ($VERSION). Merge it into a sync branch."
