#!/usr/bin/env bash
# 把官方仓库（upstream）的新提交合进本地 main，然后推到你自己的 fork（origin）。
#
#   bash tooling/sync-upstream.sh          # 先看官方新增了什么，再问要不要合
#   bash tooling/sync-upstream.sh --yes    # 不问，直接合 + 推
#
# 需要两个 remote：
#   origin    git@github.com:<你的账号>/dsh-Go.git     （你自己的 fork）
#   upstream  git@github.com:ccch1mneyyy/dsh-Go.git    （官方）
set -euo pipefail

cd "$(dirname "$0")/.."

assume_yes=0
[ "${1:-}" = "--yes" ] && assume_yes=1

branch=main
git fetch upstream --prune --tags
git fetch origin --prune

if ! git rev-parse --verify --quiet "refs/remotes/upstream/${branch}" >/dev/null; then
  echo "没有 upstream/${branch}，先加 remote：git remote add upstream git@github.com:ccch1mneyyy/dsh-Go.git" >&2
  exit 1
fi

echo "== 官方 ${branch} 上我们还没有的提交 =="
git --no-pager log --oneline --no-decorate "HEAD..upstream/${branch}" | head -30
behind=$(git rev-list --count "HEAD..upstream/${branch}")
ahead=$(git rev-list --count "upstream/${branch}..HEAD")
echo
echo "落后官方 ${behind} 个提交，本地独有 ${ahead} 个提交。"

if [ "${behind}" -eq 0 ]; then
  echo "已经是最新的。"
  exit 0
fi

echo
echo "== 合进来会改动的文件 =="
git --no-pager diff --stat "HEAD...upstream/${branch}" | tail -20

if [ "${assume_yes}" -eq 0 ]; then
  read -r -p "现在合并 upstream/${branch} 到 ${branch}？[y/N] " answer
  case "${answer}" in
    y | Y) ;;
    *) echo "没动。" && exit 0 ;;
  esac
fi

if [ -n "$(git status --porcelain)" ]; then
  echo "工作区不干净，先提交或 stash：" >&2
  git status --short >&2
  exit 1
fi

git switch "${branch}"
git merge --no-edit "upstream/${branch}"

echo
echo "== 合并完成，跑一遍我们改过的那部分测试 =="
echo "  cd app && flutter test test/usage"
echo
if [ "${assume_yes}" -eq 1 ]; then
  git push origin "${branch}"
else
  read -r -p "推到 origin/${branch}？[y/N] " answer
  case "${answer}" in
    y | Y) git push origin "${branch}" ;;
    *) echo "没推。等你自己 git push origin ${branch}。" ;;
  esac
fi
