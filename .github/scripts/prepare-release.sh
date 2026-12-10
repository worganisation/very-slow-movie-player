#!/usr/bin/env bash
# Open a release-preparation PR containing the version metadata in the checkout.
set -euo pipefail

version=$1
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
branch="release-preparation/$version"
base=$(git rev-parse HEAD)

existing_pr=$(gh pr list --repo "$GITHUB_REPOSITORY" --state open --base main \
  --head "$branch" --json url --jq '.[0].url // empty')
if [[ -n "$existing_pr" ]]; then
  printf 'Review and merge the existing release-preparation PR, then dispatch Semantic Release again with the same release level.\n\n%s\n' \
    "$existing_pr" >> "$GITHUB_STEP_SUMMARY"
  exit 0
fi

files=(pyproject.toml uv.lock very_slow_movie_player/__init__.py)
if git diff --quiet HEAD || ! git diff --quiet HEAD -- . ":(exclude)${files[0]}" \
  ":(exclude)${files[1]}" ":(exclude)${files[2]}"; then
  echo "::error::Expected changes confined to the three release metadata files"
  exit 1
fi

ref="repos/$GITHUB_REPOSITORY/git/ref/heads/$branch"
if ! branch_head=$(gh api "$ref" --jq .object.sha 2>/dev/null); then
  branch_head=$(gh api "repos/$GITHUB_REPOSITORY/git/refs" --method POST \
    -f ref="refs/heads/$branch" -f sha="$base" --jq .object.sha)
fi

if [[ "$branch_head" == "$base" ]]; then
  query=$(cat <<'GRAPHQL'
mutation($input: CreateCommitOnBranchInput!) {
  createCommitOnBranch(input: $input) { commit { oid } }
}
GRAPHQL
  )
  branch_head=$(
    jq -n --arg query "$query" --arg repo "$GITHUB_REPOSITORY" --arg branch "$branch" \
      --arg base "$base" --arg headline "chore: prepare $version release" \
      --rawfile project "${files[0]}" --rawfile lock "${files[1]}" --rawfile runtime "${files[2]}" '
      {query: $query, variables: {input: {
        branch: {repositoryNameWithOwner: $repo, branchName: $branch},
        expectedHeadOid: $base,
        message: {headline: $headline},
        fileChanges: {additions: [
          {path: "pyproject.toml", contents: ($project | @base64)},
          {path: "uv.lock", contents: ($lock | @base64)},
          {path: "very_slow_movie_player/__init__.py", contents: ($runtime | @base64)}
        ]}
      }}}' | gh api graphql --input - --jq .data.createCommitOnBranch.commit.oid
  )
else
  git fetch --quiet origin "$branch"
  if [[ "$(git rev-parse FETCH_HEAD)" != "$branch_head" || "$(git rev-parse FETCH_HEAD^)" != "$base" ]] ||
    ! git diff --quiet FETCH_HEAD; then
    echo "::error::The release-preparation branch has diverged from this checkout"
    exit 1
  fi
fi

gh api "repos/$GITHUB_REPOSITORY/commits/$branch_head" --jq .commit.verification.verified | grep -qx true

pr_url=$(gh pr create --repo "$GITHUB_REPOSITORY" --base main --head "$branch" \
  --title "chore: prepare $version release" --label non-functional --body-file - <<EOF
<details>
<summary>Summary</summary>

Prepare Very Slow Movie Player $version by updating the project metadata, runtime version and lockfile together.

</details>

After review and merge, dispatch Semantic Release again with the same release level.
EOF
)
printf 'Review and merge the release-preparation PR, then dispatch Semantic Release again with the same release level.\n\n%s\n' \
  "$pr_url" >> "$GITHUB_STEP_SUMMARY"
