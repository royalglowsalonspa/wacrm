#!/usr/bin/env bash
set -euo pipefail

upstream_url=https://github.com/ArnasDon/wacrm.git
sync_branch=sync/upstream
sync_ref=refs/heads/$sync_branch

git fetch --no-tags "$upstream_url" refs/heads/main
upstream=$(git rev-parse FETCH_HEAD)
git fetch --no-tags origin \
  refs/heads/main:refs/remotes/origin/main \
  refs/heads/dev:refs/remotes/origin/dev
main=$(git rev-parse origin/main)
dev=$(git rev-parse origin/dev)
integrated=$(git merge-base "$dev" "$upstream")

{
  echo '## Upstream synchronization'
  printf '\n- Upstream HEAD: %s\n- Integrated into dev: %s\n' "$upstream" "$integrated"
} >> "$GITHUB_STEP_SUMMARY"

if ! git merge-base --is-ancestor "$main" "$upstream"; then
  echo "::error::main has diverged from upstream main. Review the branch before syncing."
  exit 1
fi
if [ "$main" != "$upstream" ]; then
  # The Actions token cannot write workflow files. Keep the mirror exact
  # and require a reviewed fast-forward when upstream changes those files.
  workflow_files=$(git diff --name-only "$main" "$upstream" -- .github/workflows/)
  if [ -n "$workflow_files" ]; then
    {
      echo '### Maintainer action required'
      echo 'Review the upstream workflow changes below and fast-forward main and sync/upstream using the procedure in UPSTREAM.md.'
      printf '\n~~~text\n%s\n~~~\n' "$workflow_files"
    } >> "$GITHUB_STEP_SUMMARY"
    echo '::error::Upstream changed GitHub workflows. Follow the reviewed fast-forward steps in UPSTREAM.md.'
    exit 1
  fi
  git push origin "$upstream:refs/heads/main"
fi

if [ "$integrated" = "$upstream" ]; then
  echo 'dev already includes the latest upstream commit.' >> "$GITHUB_STEP_SUMMARY"
  exit 0
fi

# A reviewed resolution branch already contains the upstream commit. Leave
# its CI and review in place instead of recreating the conflicting PR.
resolution="sync/resolve-${upstream:0:7}"
resolution_pr=$(gh pr list --state open --base dev --head "$resolution" --limit 2 \
  --json number,headRefOid,isCrossRepository \
  --jq 'map(select(.isCrossRepository == false)) | if length > 1 then error("multiple resolution PRs") else .[0] | select(.) | [.number, .headRefOid] | @tsv end')
if [ -n "$resolution_pr" ]; then
  read -r number head <<< "$resolution_pr"
  git fetch --no-tags origin "refs/heads/$resolution"
  if [ "$(git rev-parse FETCH_HEAD)" != "$head" ] || ! git merge-base --is-ancestor "$upstream" "$head"; then
    echo '::error::The resolution branch does not contain the expected upstream commit. Verify the PR.'
    exit 1
  fi
  printf '\n[Resolution PR #%s](https://github.com/%s/pull/%s) is awaiting CI and review.\n' "$number" "$GH_REPO" "$number" >> "$GITHUB_STEP_SUMMARY"
  exit 0
fi

# Check the currently shared branch from the server before updating it.
existing=$(git ls-remote --heads origin "$sync_ref" | cut -f1)
if [ -n "$existing" ] && [ "$existing" != "$upstream" ]; then
  git fetch --no-tags origin "$sync_ref"
  existing=$(git rev-parse FETCH_HEAD)
  if ! git merge-base --is-ancestor "$existing" "$upstream"; then
    echo "::error::$sync_branch contains changes outside upstream. Resolve on a separate sync/* branch."
    exit 1
  fi
fi
if [ "$existing" != "$upstream" ]; then
  git push origin "$upstream:$sync_ref"
fi

body=$(mktemp)
merge_result=$(mktemp)
trap 'rm -f "$body" "$merge_result"' EXIT
conflicts=false
if git merge-tree --write-tree "$dev" "$upstream" > "$merge_result" 2>&1; then
  :
else
  case "$?" in
    1) conflicts=true ;;
    *) cat "$merge_result" >&2; exit 1 ;;
  esac
fi

{
  echo 'Review the upstream diff, release notes, breaking changes, and database migrations before merging.'
  printf '\n| Revision | Commit |\n| --- | --- |\n| Integrated into dev | \x60%s\x60 |\n| Proposed upstream tip | \x60%s\x60 |\n' "$integrated" "$upstream"
  printf '\n### Recent upstream commits\n\n~~~text\n'
  git log -n 20 --format='%h %s' "$integrated..$upstream"
  printf '~~~\n\n### Database changes\n\n'
  migration_files=$(git diff --name-status "$integrated" "$upstream" -- supabase)
  if [ -n "$migration_files" ]; then
    printf '~~~text\n%s\n~~~\n' "$migration_files"
  else
    echo 'No changed files under supabase/.'
  fi
  printf '\n[CI runs](https://github.com/%s/actions/workflows/royal-glow-ci.yml)\n' "$GH_REPO"
  if [ "$conflicts" = true ]; then
    printf '\n### Merge conflicts\n\n'
    echo 'Create a resolution branch from dev, merge the proposed upstream commit, resolve the conflicts, and open a replacement PR. Keep sync/upstream reserved for automation.'
    printf '\n~~~text\n'
    LC_ALL=C sed -n '/^CONFLICT /p' "$merge_result"
    printf '~~~\n'
  fi
} > "$body"

pr=$(gh pr list --state open --base dev --head "$sync_branch" --limit 2 --json number \
  --jq 'if length > 1 then error("multiple upstream PRs") else .[0].number // empty end')
if [ -z "$pr" ]; then
  # Use the GitHub API with explicit same-repository branches to preserve fork ancestry.
  pr=$(gh api --method POST "repos/$GH_REPO/pulls" \
    -f title='Sync upstream WACRM into dev' -f base=dev -f head="$sync_branch" \
    -F "body=@$body" --jq .number)
else
  gh api --method PATCH "repos/$GH_REPO/pulls/$pr" -F "body=@$body" --silent
fi
printf '\n[Integration PR #%s](https://github.com/%s/pull/%s)\n' "$pr" "$GH_REPO" "$pr" >> "$GITHUB_STEP_SUMMARY"

if [ "$conflicts" = true ]; then
  echo '::error::Upstream merge conflicts require manual resolution. See the integration PR.'
  exit 1
fi

# GitHub puts pull_request runs created by its workflow token behind an approval.
# The explicit dispatch runs the trusted CI definition on dev and tests the PR merge.
gh workflow run royal-glow-ci.yml --ref dev -f "pull_request=$pr" -f "head_sha=$upstream"
