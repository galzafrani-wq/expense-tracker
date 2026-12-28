"""Gemini diagnoses -> Claude fixes -> files written to the working tree.

Usage: python orchestrator.py <failed-logs.txt>
Writes the PR description to .ai-healer-pr.md and sets `fixed=true|false`
in $GITHUB_OUTPUT. The workflow commits and opens the PR.
"""
import os
import sys
from pathlib import Path

from claude_fixer import propose_fix
from gemini_analyzer import analyze

REPO = Path(os.environ.get("REPO_ROOT") or Path(__file__).resolve().parent.parent).resolve()
FORBIDDEN_PREFIXES = (".github/", ".ai-healer/", ".git/")


def set_output(key: str, value: str) -> None:
    path = os.environ.get("GITHUB_OUTPUT")
    if path:
        with open(path, "a", encoding="utf-8") as fh:
            fh.write(f"{key}={value}\n")


def safe_target(rel: str) -> Path | None:
    target = (REPO / rel).resolve()
    if REPO not in target.parents or rel.replace("\\", "/").startswith(FORBIDDEN_PREFIXES):
        return None
    return target


def main() -> int:
    logs = Path(sys.argv[1]).read_text(encoding="utf-8", errors="replace")

    diagnosis = analyze(logs)
    print("--- Gemini diagnosis ---\n" + diagnosis)
    if diagnosis.startswith("NOT_FIXABLE"):
        set_output("fixed", "false")
        return 0

    fix = propose_fix(REPO, diagnosis, logs)
    written = []
    for item in fix.get("files", []):
        target = safe_target(item["path"])
        if target is None:
            print(f"Skipping disallowed path: {item['path']}")
            continue
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(item["content"], encoding="utf-8")
        written.append(item["path"])

    if not written:
        set_output("fixed", "false")
        return 0

    (REPO / ".ai-healer-pr.md").write_text(
        f"## AI auto-heal\n\n{fix.get('summary', '')}\n\n### Diagnosis (Gemini)\n\n{diagnosis}\n\n"
        "### Files changed (Claude)\n\n" + "\n".join(f"- `{p}`" for p in written)
        + "\n\n> Generated automatically. Review before merging.\n",
        encoding="utf-8",
    )
    set_output("fixed", "true")
    return 0


if __name__ == "__main__":
    sys.exit(main())
