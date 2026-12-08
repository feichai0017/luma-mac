#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/luma-worktrees.XXXXXXXX)"
if [[ $# -gt 1 || ( $# -eq 1 && $1 != --native-volume ) ]]; then exit 2; fi
volume="$scratch/volume"
cleanup() {
    if [[ -d "$volume" && "$(stat -f %d "$volume")" != "$(stat -f %d "$scratch")" ]]; then
        hdiutil detach -quiet "$volume" || { echo "Could not detach fixture volume: $volume" >&2; return 1; }
    fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
xcrun swiftc -O -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
  Sources/DailyMac/{CareFiles,AgentRetentionSettings,MaintenanceRule,MaintenanceRuleStore,AgentArtifacts,AgentArtifactsCatalog,AgentArtifactsFiles,AgentCleanupJournal,WorktreeAudit,WorktreeAuditGit,WorktreeAuditCache,WorktreeAuditRetirement}.swift \
  Tests/Smoke/WorktreeAuditSmoke.swift -o "$scratch/run"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=Fixture GIT_COMMITTER_NAME=Fixture
export GIT_AUTHOR_EMAIL=fixture@example.invalid GIT_COMMITTER_EMAIL=fixture@example.invalid
base="$scratch"
if [[ $# -eq 1 ]]; then
    mkdir "$volume"
    hdiutil create -quiet -volname LumaGitFixture -size 64m -fs HFS+ "$scratch/fixture.dmg"
    hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$volume" "$scratch/fixture.dmg"
    base="$volume/fixture"
    mkdir "$base"
fi
root="$base/main"
linked="$base/linked checkout"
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
ln -s "$base" "$linked/node_modules/external-link"
cd /
"$scratch/run" "$root" "$linked" "$base" "$@"
