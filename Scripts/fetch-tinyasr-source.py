"""Fetch only build inputs from the pinned upstream commit."""
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess
import sys

revision, directory = sys.argv[1:]
root = Path(directory)
if (root / ".source-revision").exists() and (root / ".source-revision").read_text() == revision:
    sys.exit(0)

def curl(url):
    return subprocess.check_output(["curl", "-fsSL", "--retry", "2", "--max-time", "35", url])

tree = json.loads(curl(f"https://api.github.com/repos/dkaraush/tinyasr/git/trees/{revision}?recursive=1"))
if tree.get("truncated"):
    raise RuntimeError("The TinyASR source manifest was truncated")
paths = [entry["path"] for entry in tree["tree"] if entry["type"] == "blob" and (
    entry["path"].startswith(("src/", "include/"))
    or entry["path"] in {"Cargo.toml", "README.md", "LICENSE"}
)]

def download(path):
    target = root / path
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(curl(f"https://raw.githubusercontent.com/dkaraush/tinyasr/{revision}/{path}"))

with ThreadPoolExecutor(max_workers=12) as pool:
    list(pool.map(download, paths))
(root / ".source-revision").write_text(revision)
