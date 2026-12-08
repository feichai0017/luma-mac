#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/luma-worktrees.XXXXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -O -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
  Sources/DailyMac/{CareFiles,AgentRetentionSettings,AgentArtifacts,AgentArtifactsCatalog,AgentArtifactsFiles,AgentCleanupJournal,WorktreeAudit,WorktreeAuditGit,WorktreeAuditCache}.swift \
  Tests/Smoke/WorktreeAuditSmoke.swift -o "$scratch/run"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=Fixture GIT_COMMITTER_NAME=Fixture
export GIT_AUTHOR_EMAIL=fixture@example.invalid GIT_COMMITTER_EMAIL=fixture@example.invalid
root="$scratch/main"
linked="$scratch/linked checkout"
git init -qb main "$root"
printf '%s\n' '__pycache__/' 'node_modules/' > "$root/.gitignore"
echo 'x = 42' > "$root/main.py"
git -C "$root" add .
git -C "$root" commit -qm init
git -C "$root" remote add origin "$scratch/unused"
git -C "$root" update-ref refs/remotes/origin/main HEAD
git -C "$root" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
git -C "$root" worktree add -qb task "$linked"
git -C "$linked" branch -u origin/main >/dev/null
python3 -m py_compile "$linked/main.py"
mkdir -p "$linked/node_modules/fixture"
dd if=/dev/urandom of="$linked/node_modules/fixture/index.js" bs=4096 count=8 2>/dev/null
ln -s "$scratch" "$linked/node_modules/external-link"
cd /
"$scratch/run" "$root" "$linked" "$scratch"
