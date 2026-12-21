#!/usr/bin/env bash
set -euo pipefail

REQUIRED_SKILLS=(git-worktree dimon-mode)
DIRS=("${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}" "${AGENTS_SKILLS_DIR:-$HOME/.agents/skills}")

missing=0
for dir in "${DIRS[@]}"; do
  for name in "${REQUIRED_SKILLS[@]}"; do
    [ -f "$dir/$name/SKILL.md" ] && continue
    printf 'missing %s in %s\n' "$name" "$dir"
    missing=$((missing + 1))
  done
done

[ "$missing" -gt 0 ] && echo 'fix: 在 my-skills 主目录运行 bash scripts/link-skills.sh'
echo "summary missing=$missing"
[ "$missing" -eq 0 ]
