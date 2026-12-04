#!/usr/bin/env python3
"""Generate a short tech post via the OpenAI-compatible 100milionseek API."""
import json, os, urllib.request
from datetime import datetime, timezone

API_BASE = "https://100milionseek.top/v1"
MODEL = "deepseek-v4.1-flash-free"
DEFAULT_KEY = "hms-Hi3dA4gCx6elpYKY5b87pnwztxPz7rUOq_b4wqLHadA"
TOPICS = [
    "Why SQLite is still the most deployed database in the world",
    "A practical guide to idempotency keys in distributed systems",
    "How HTTP caching really works, in five minutes",
    "The hidden cost of premature abstraction",
    "Understanding backpressure in streaming systems",
    "What 'eventually consistent' actually means",
    "A short note on writing readable commit messages",
]
def call_api(key, topic):
    payload = {"model": MODEL, "max_tokens": 1200, "messages": [
        {"role": "system", "content": "You are a concise technical writer. Write clearly and avoid filler."},
        {"role": "user", "content": f"Write a short, insightful post (about 200 words) about: {topic}"}]}
    req = urllib.request.Request(f"{API_BASE}/chat/completions",
        data=json.dumps(payload).encode("utf-8"),
        headers={"Authorization": f"Bearer {key}", "Content-Type": "application/json", "User-Agent": "openclaw-post-gen/1.0"}, method="POST")
    with urllib.request.urlopen(req, timeout=60) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    return data["choices"][0]["message"]["content"].strip()
def main():
    now = datetime.now(timezone.utc)
    topic = TOPICS[now.hour % len(TOPICS)]
    key = os.environ.get("HMS_API_KEY") or DEFAULT_KEY
    try:
        body = call_api(key, topic); source = f"OpenClaw agent via `{MODEL}` (100milionseek)"
    except Exception as exc:
        body = "API unavailable; placeholder post. See workflow logs. " + str(exc)
        source = f"offline fallback ({type(exc).__name__})"
    stamp = now.strftime("%Y-%m-%dT%H%MZ")
    path = f"posts/{stamp}.md"
    content = f"# {topic}\n\n> Generated: {now.isoformat()}  \n> Source: {source}\n\n{body}\n"
    with open(path, "w", encoding="utf-8") as fh: fh.write(content)
    print(f"Wrote {path} ({len(body)} chars)")
if __name__ == "__main__": main()
