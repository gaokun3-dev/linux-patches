#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Replay this repository's patch queue onto a kernel tree with deterministic commits.

  scripts/replay.py <kernel-tree> [--branch <branch>] [--tag]

The kernel tree must be a clean git worktree containing BASE_COMMIT from
base.conf. This tool checks out BASE_COMMIT (detached HEAD) and applies each
patch in series sequentially using git am, without a three-way fallback: a
three-way merge needs the blobs a patch was made against, which only some
clones have, so every patch must apply cleanly on top of the previous ones.

This repository must be a full clone: patch dates come from its history, and
in a shallow clone every patch would get the date of the newest commit.

Replaying the same queue commit always yields identical commit hashes:
- The committer is always github-actions[bot], wherever the replay runs, so a
  local replay reproduces the commits that CI tags. Authors come from the
  patches.
- Each patch's author date and committer date are set to the timestamp of the
  last commit in this repository that modified that patch file, so editing a
  patch leaves all preceding commit hashes unchanged.
A "Patch: <patch-path>" trailer is appended to each commit to record its source.

--branch: record the result on this branch in the kernel tree.
--tag: tag the result as q-<first-12-chars-of-queue-HEAD>.
KernelSU is not kept in this repository and is integrated by the build flow.
Uses only the Python standard library.
"""
import argparse
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# The identity GitHub Actions commits with. It is part of every commit hash, so
# it is fixed here instead of taken from the local git configuration.
COMMITTER_NAME = "github-actions[bot]"
COMMITTER_EMAIL = "41898282+github-actions[bot]@users.noreply.github.com"


def die(msg):
    sys.exit(f"replay: error: {msg}")


def run(cwd, *args, env=None, check=True):
    r = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True, env=env)
    if check and r.returncode:
        die(f"git {' '.join(args)} failed in {cwd}:\n{(r.stdout + r.stderr).strip()}")
    return r


def read_conf(path):
    conf = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            conf[k.strip()] = v.strip()
    return conf


def last_change(path):
    """Return the Unix timestamp of the last commit modifying path in this repo."""
    ts = run(ROOT, "log", "-1", "--format=%ct", "--", str(path)).stdout.strip()
    if not ts:
        die(f"no commit history found for {path}")
    return ts


def main():
    ap = argparse.ArgumentParser(description="Replay the patch queue onto a kernel tree")
    ap.add_argument("tree")
    ap.add_argument("--branch")
    ap.add_argument("--tag", action="store_true")
    a = ap.parse_args()

    tree = Path(a.tree).resolve()
    if run(tree, "rev-parse", "--is-inside-work-tree", check=False).stdout.strip() != "true":
        die(f"{tree} is not a git worktree")
    if run(ROOT, "rev-parse", "--is-shallow-repository").stdout.strip() == "true":
        die(f"{ROOT} is a shallow clone: patch dates come from its history, "
            "fetch it in full first ('git fetch --unshallow', or fetch-depth: 0 in GitHub Actions)")
    if run(ROOT, "status", "--porcelain", "--", "series", "base.conf", "patches").stdout:
        die("patch queue has uncommitted changes: commit timestamps are replay inputs, please commit first")
    if run(tree, "status", "--porcelain").stdout:
        die(f"{tree} has uncommitted changes")
    base = read_conf(ROOT / "base.conf")
    if run(tree, "cat-file", "-e", f"{base['BASE_COMMIT']}^{{commit}}", check=False).returncode:
        die(f"{tree} does not contain baseline {base['BASE_TAG']} ({base['BASE_COMMIT']})")

    env = dict(os.environ, GIT_COMMITTER_NAME=COMMITTER_NAME, GIT_COMMITTER_EMAIL=COMMITTER_EMAIL)

    series = [l.strip() for l in (ROOT / "series").read_text().splitlines()
              if l.strip() and not l.startswith("#")]
    run(tree, "checkout", "-q", "--detach", base["BASE_COMMIT"])
    for n, rel in enumerate(series, 1):
        date = f"@{last_change(ROOT / rel)} +0000"
        e = dict(env, GIT_COMMITTER_DATE=date, GIT_AUTHOR_DATE=date)
        r = run(tree, "am", "-q", "--ignore-date", str(ROOT / rel), env=e, check=False)
        if r.returncode:
            die(f"failed to apply patch {n}/{len(series)}: {rel}\n{(r.stdout + r.stderr).strip()}\n"
                f"Regenerate the patch against the tree the previous patches produce.\n"
                f"Kernel tree left mid-am; run 'git -C {tree} am --abort' to abort")
        # --ignore-date sets the author date to the current time; override it with the deterministic date
        run(tree, "commit", "-q", "--amend", "--no-edit", f"--date={date}",
            "--trailer", f"Patch: {rel}", env=e)

    head = run(tree, "rev-parse", "HEAD").stdout.strip()
    queue = run(ROOT, "rev-parse", "HEAD").stdout.strip()
    if a.branch:
        run(tree, "branch", "-f", a.branch, head)
    if a.tag:
        run(tree, "tag", "-f", f"q-{queue[:12]}", head)
    print(f"Replay complete: {len(series)} patches")
    print(f"  queue {queue[:12]}, baseline {base['BASE_TAG']}")
    print(f"  HEAD  {head}")
    print(f"  tree  {run(tree, 'rev-parse', 'HEAD^{tree}').stdout.strip()}")


if __name__ == "__main__":
    main()
