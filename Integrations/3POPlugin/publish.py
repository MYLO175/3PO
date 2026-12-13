#!/usr/bin/env python3
"""Publish the Claude app plugin to its Git marketplace repository.

Builds from this source into a temporary folder, replaces the repository's
contents with the generated marketplace, commits and pushes. The Claude
account then syncs the new version from GitHub. Refuses to publish changed
content under an unchanged version, and a repository with local edits.
"""

from __future__ import annotations

import argparse
import json
import shutil
import subprocess
import tempfile
from pathlib import Path

import importlib.util

SOURCE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("threepo_plugin_build", SOURCE / "build.py")
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)

DEFAULT_REPOSITORY = Path.home() / "Developer/3po-plugin"


def git(repository: Path, *arguments: str) -> str:
    return subprocess.run(["git", "-C", str(repository), *arguments], check=True,
                          capture_output=True, text=True).stdout.strip()


def tree(root: Path) -> dict[str, bytes]:
    return {path.relative_to(root).as_posix(): path.read_bytes()
            for path in sorted(root.rglob("*")) if path.is_file() and ".git" not in path.relative_to(root).parts}


def publish(repository: Path, push: bool = True) -> str:
    if not (repository / ".git").is_dir():
        raise SystemExit(f"Not a Git checkout: {repository}")
    if git(repository, "status", "--porcelain"):
        raise SystemExit("The marketplace checkout has local changes; commit or discard them first.")
    with tempfile.TemporaryDirectory(prefix="3po-plugin-publish-") as temporary:
        report = builder.build(Path(temporary) / "build")
        generated = Path(temporary) / "build/claude-app-marketplace"
        version = report["version"]
        current, new = tree(repository), tree(generated)
        if current == new:
            return f"Nothing to publish: {version} is already in the marketplace."
        listed = repository / ".claude-plugin/marketplace.json"
        if listed.is_file() and json.loads(listed.read_text())["plugins"][0]["version"] == version:
            raise SystemExit(f"Content changed but the version is still {version}; raise it in catalog.json first.")
        for relative in current:
            (repository / relative).unlink()
        for relative, data in new.items():
            target = repository / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
        for folder in sorted((p for p in repository.rglob("*") if p.is_dir() and ".git" not in p.parts), reverse=True):
            if not any(folder.iterdir()):
                folder.rmdir()
    git(repository, "add", "-A")
    git(repository, "commit", "-q", "-m", f"3PO plugin {version}")
    if push:
        git(repository, "push", "-q", "origin", "HEAD")
    return f"Published 3PO plugin {version}" + ("" if push else " (committed, not pushed)") + "."


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository", type=Path, default=DEFAULT_REPOSITORY)
    parser.add_argument("--no-push", action="store_true")
    options = parser.parse_args()
    print(publish(options.repository.expanduser(), push=not options.no_push))


if __name__ == "__main__":
    main()
