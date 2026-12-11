#!/usr/bin/env bash
set -euo pipefail

# Checks whether refs/laravel/rust-framework/docs/ has drifted from the commit
# pinned in skills/laravel-rust-versions.json, and maps changed docs to affected
# laravel-rust-* skills.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
MANIFEST="${1:-$REPO_ROOT/skills/laravel-rust-versions.json}"
FRAMEWORK_DIR="${2:-$REPO_ROOT/refs/laravel/rust-framework}"

if [[ ! -f "$MANIFEST" ]]; then
  echo "error: version manifest not found at $MANIFEST" >&2
  exit 1
fi

if [[ ! -d "$FRAMEWORK_DIR/.git" ]]; then
  echo "error: rust-framework git checkout not found at $FRAMEWORK_DIR" >&2
  exit 1
fi

python3 - "$MANIFEST" "$FRAMEWORK_DIR" <<'PY'
import json, subprocess, sys

manifest_path, fw_dir = sys.argv[1], sys.argv[2]
with open(manifest_path, "r", encoding="utf-8") as f:
    manifest = json.load(f)

baseline = manifest["baseline"]
pinned = baseline["rust_framework_commit"]
pinned_ver = baseline["laravel_rust_version"]

def git(*args):
    return subprocess.check_output(["git", "-C", fw_dir, *args], text=True).strip()

head = git("rev-parse", "HEAD")
head_short = git("rev-parse", "--short", "HEAD")
head_subject = git("log", "-1", "--format=%s")

print(f"Pinned baseline : laravel-rust {pinned_ver} @ {pinned[:8]}")
print(f"Local checkout  : {head_short} ({head_subject})")

if head == pinned:
    print(f"Status          : UP TO DATE (0 drifted docs across {len(manifest['skills'])} skills)")
    sys.exit(0)

changed = git("diff", "--name-only", f"{pinned}..{head}", "--", "docs/").splitlines()
changed_docs = sorted({p.removeprefix("docs/") for p in changed if p.startswith("docs/") and p.endswith(".md")})

if not changed_docs:
    print(f"Status          : COMMIT ADVANCED ({pinned[:8]}..{head_short}) but 0 docs/*.md files changed.")
    sys.exit(0)

doc_to_skills = {}
for skill, meta in manifest["skills"].items():
    for d in meta["docs"]:
        doc_to_skills.setdefault(d, []).append(skill)

affected = {}
unmapped = []
for d in changed_docs:
    skills = doc_to_skills.get(d)
    if skills:
        for s in skills:
            affected.setdefault(s, []).append(d)
    else:
        unmapped.append(d)

print(f"\nDRIFT DETECTED: {len(changed_docs)} doc(s) changed since {pinned[:8]}:")
for skill in sorted(affected):
    print(f"  - {skill}: {', '.join(affected[skill])}")
if unmapped:
    print(f"  - [UNMAPPED NEW/OTHER DOCS]: {', '.join(unmapped)}")

print("\nInspect diffs with:")
print(f"  git -C {fw_dir} diff {pinned[:8]}..{head_short} -- docs/")
sys.exit(2)
PY
