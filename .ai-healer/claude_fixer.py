"""Claude: turn a diagnosis into concrete file edits."""
import json
import os
import re
from pathlib import Path

import anthropic

MODEL = os.environ.get("CLAUDE_MODEL", "claude-sonnet-4-5")
MAX_FILE_CHARS = 20_000

SYSTEM = """You fix failing CI in a repository. Reply with ONLY a JSON object:
{"summary": "<one line>", "files": [{"path": "<repo-relative path>", "content": "<full new file content>"}]}
Rules: minimal change, full file contents, never touch .github/ or .ai-healer/,
never weaken or delete tests just to make them pass, never add secrets."""


def _referenced_files(repo: Path, diagnosis: str) -> dict[str, str]:
    files: dict[str, str] = {}
    for candidate in set(re.findall(r"[\w./-]+\.\w+", diagnosis)):
        path = (repo / candidate).resolve()
        if path.is_file() and repo in path.parents:
            files[path.relative_to(repo).as_posix()] = path.read_text(
                encoding="utf-8", errors="replace"
            )[:MAX_FILE_CHARS]
    return files


def propose_fix(repo: Path, diagnosis: str, logs: str) -> dict:
    client = anthropic.Anthropic(api_key=os.environ["ANTHROPIC_API_KEY"])
    context = "\n\n".join(
        f"=== {name} ===\n{body}" for name, body in _referenced_files(repo, diagnosis).items()
    )
    message = client.messages.create(
        model=MODEL,
        max_tokens=16_000,
        system=SYSTEM,
        messages=[
            {
                "role": "user",
                "content": f"Diagnosis:\n{diagnosis}\n\nLog tail:\n{logs[-8000:]}\n\nCurrent files:\n{context}",
            }
        ],
    )
    text = "".join(b.text for b in message.content if b.type == "text")
    match = re.search(r"\{.*\}", text, re.DOTALL)
    if not match:
        raise ValueError("Claude returned no JSON")
    return json.loads(match.group(0))
