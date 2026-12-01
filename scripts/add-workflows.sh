#!/usr/bin/env bash
# Adds the org trigger workflows to every repo listed in repos.txt:
#   - inherit-parent.yml  -> every repo
#   - discord.yml         -> only repos that have the DISCORD_THREAD_ID variable set
#
#   ./add-workflows.sh repos.txt           # dry run: only shows what would happen
#   ./add-workflows.sh repos.txt --apply   # actually does it
#
# For each repo: commits the files to the repo's default branch. If that's not
# allowed (branch protection), it opens a PR instead. Files that already exist
# are skipped, so it's safe to run again (e.g. after setting up more Discord threads).
# Lines in repos.txt starting with # are ignored.

ORG=zurich-uas-racing
PR_BRANCH=add-org-workflows

LIST=${1:?usage: $0 repos.txt [--apply]}
APPLY=${2:-}

INHERIT_PATH=.github/workflows/inherit-parent.yml
INHERIT_MSG="Add inherit-parent workflow for sub-issues"
INHERIT_CONTENT='name: Inherit from parent issue
on:
  issues:
    types: [opened]
jobs:
  inherit:
    uses: zurich-uas-racing/.github/.github/workflows/inherit-parent.yml@main
    secrets: inherit'

DISCORD_PATH=.github/workflows/discord.yml
DISCORD_MSG="Add Discord PR notification workflow"
DISCORD_CONTENT='name: Discord notify
on:
  pull_request:
    types: [opened, reopened, closed, ready_for_review, converted_to_draft, review_requested]
  pull_request_review:
    types: [submitted]

permissions:
  pull-requests: write

jobs:
  notify:
    uses: zurich-uas-racing/.github/.github/workflows/discord-pr.yml@main
    with:
      thread_id: ${{ vars.DISCORD_THREAD_ID }}
    secrets: inherit'

PR_BODY="Adds the org-wide trigger workflows. The logic lives in zurich-uas-racing/.github; these files only trigger it.
- inherit-parent.yml: new sub-issues get the labels, milestone, issue type and project fields of their parent issue.
- discord.yml (only if DISCORD_THREAD_ID is set): PR events are posted to this repo's thread in #github-notifications."

has_file() {
  gh api "repos/$ORG/$1/contents/$3?ref=$2" >/dev/null 2>&1
}

put_file() {
  gh api -X PUT "repos/$ORG/$1/contents/$3" -f message="$5" \
    -f content="$(printf '%s\n' "$4" | base64 -w0)" -f branch="$2" >/dev/null 2>&1
}

while read -r repo; do
  [[ -z "$repo" || "$repo" == \#* ]] && continue

  default=$(gh api "repos/$ORG/$repo" -q .default_branch 2>/dev/null) \
    || { echo "FAIL  $repo (can't read repo)"; continue; }

  todo=()
  has_file "$repo" "$default" "$INHERIT_PATH" || todo+=(inherit)
  if gh api "repos/$ORG/$repo/actions/variables/DISCORD_THREAD_ID" >/dev/null 2>&1; then
    has_file "$repo" "$default" "$DISCORD_PATH" || todo+=(discord)
  fi

  if [[ ${#todo[@]} -eq 0 ]]; then
    echo "SKIP  $repo (nothing to add)"; continue
  fi

  if [[ "$APPLY" != --apply ]]; then
    echo "WOULD $repo: ${todo[*]} (commit to $default, or PR if protected)"; continue
  fi

  branch=$default
  for f in "${todo[@]}"; do
    if [[ $f == inherit ]]; then path=$INHERIT_PATH content=$INHERIT_CONTENT msg=$INHERIT_MSG
    else path=$DISCORD_PATH content=$DISCORD_CONTENT msg=$DISCORD_MSG; fi

    if [[ $branch == "$default" ]] && ! put_file "$repo" "$branch" "$path" "$content" "$msg"; then
      sha=$(gh api "repos/$ORG/$repo/git/ref/heads/$default" -q .object.sha 2>/dev/null) \
        || { echo "FAIL  $repo (can't read $default)"; continue 2; }
      gh api -X POST "repos/$ORG/$repo/git/refs" \
        -f ref="refs/heads/$PR_BRANCH" -f sha="$sha" >/dev/null 2>&1
      branch=$PR_BRANCH
    fi
    if [[ $branch == "$PR_BRANCH" ]]; then
      has_file "$repo" "$branch" "$path" || put_file "$repo" "$branch" "$path" "$content" "$msg" \
        || echo "      $repo: commit of $f to $PR_BRANCH failed"
    fi
  done

  if [[ $branch == "$default" ]]; then
    echo "DONE  $repo: ${todo[*]} (committed to $default)"
  elif url=$(gh pr create -R "$ORG/$repo" -B "$default" -H "$PR_BRANCH" \
      -t "Add org workflows (${todo[*]})" -b "$PR_BODY" 2>&1); then
    echo "PR    $repo: ${todo[*]} $url"
  else
    echo "FAIL  $repo (PR: $url)"
  fi
done < "$LIST"
