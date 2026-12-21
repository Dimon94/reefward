#!/usr/bin/env bash
set -euo pipefail

BRANCH_RE='^(fix|feat|research|chore|docs)/[a-z0-9._-]+$'
STITCH_BRANCH_RE='^stitch/([a-z0-9-]+/)?[a-z0-9._-]+$'
DEPENDABOT_RE='^dependabot/[a-z0-9_-]+(/[a-zA-Z0-9._-]+)+$'
MERGE_QUEUE_RE='^gh-readonly-queue/[a-zA-Z0-9._-]+/pr-[0-9]+-[0-9a-f]+$'

usage() {
  cat >&2 <<'EOF'
Usage:
  tools/check-git.sh [--branch NAME] [--check-main-commit] [--check-wip REF_RANGE]
EOF
}

check_branch_name() {
  local branch="$1"
  if [[ "$branch" == "main" ]]; then
    return 0
  fi
  if [[ "$branch" == *".."* ]] || [[ "$branch" =~ (^|/)\.(/|$) ]]; then
    printf 'ERROR: branch %s must not contain path traversal segments\n' "$branch" >&2
    return 1
  fi
  if [[ "$branch" =~ $MERGE_QUEUE_RE ]]; then
    return 0
  fi
  if [[ "$branch" =~ $BRANCH_RE ]] || [[ "$branch" =~ $STITCH_BRANCH_RE ]] || [[ "$branch" =~ $DEPENDABOT_RE ]]; then
    return 0
  fi
  printf 'ERROR: branch %s must match %s, %s, or %s\n' "$branch" "$BRANCH_RE" "$STITCH_BRANCH_RE" "$DEPENDABOT_RE" >&2
  return 1
}

main() {
  local branch=""
  local check_main=0
  local wip_range=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --branch)
        branch="${2:-}"
        shift 2
        ;;
      --check-main-commit)
        check_main=1
        shift
        ;;
      --check-wip)
        wip_range="${2:-}"
        shift 2
        ;;
      *)
        usage
        exit 2
        ;;
    esac
  done

  if [[ -z "$branch" ]]; then
    branch="$(git rev-parse --abbrev-ref HEAD)"
  fi
  if [[ "$check_main" -eq 1 && "$branch" == "main" ]]; then
    printf 'ERROR: direct task commits on main are forbidden; use a task worktree branch\n' >&2
    exit 1
  fi
  check_branch_name "$branch"

  if [[ -n "$wip_range" ]]; then
    local wip_hits
    wip_hits="$(git log --format='%h %s' "$wip_range" | grep -E '^[0-9a-f]+ wip:' || true)"
    if [[ -n "$wip_hits" ]]; then
      printf 'ERROR: wip: commits must not be pushed:\n%s\n' "$wip_hits" >&2
      exit 1
    fi
  fi
  printf 'ok: git branching checks passed (%s)\n' "$branch"
}

main "$@"
