"""Gemini: diagnose a failed CI run from its logs."""
import os

from google import genai

MODEL = os.environ.get("GEMINI_MODEL", "gemini-3.8-flash")
MAX_LOG_CHARS = 60_000

PROMPT = """You are a CI failure analyst for a FastAPI + vanilla JS expense tracker
(backend/ = Python, frontend/ = static JS, deploy/ = Helm, infra/ = Terraform).
Below are the logs of the failed CI steps. Identify the root cause and say exactly
which files must change and how. Be concise and concrete. If the failure looks
infrastructural/flaky (network, registry, secrets, quota) and NOT fixable by a code
change, start your answer with the single line `NOT_FIXABLE` and explain why.

--- LOGS ---
{logs}
"""


def analyze(logs: str) -> str:
    client = genai.Client(api_key=os.environ["GEMINI_API_KEY"])
    response = client.models.generate_content(
        model=MODEL, contents=PROMPT.format(logs=logs[-MAX_LOG_CHARS:])
    )
    return (response.text or "").strip()
