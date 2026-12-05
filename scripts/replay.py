#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Replay this repository's patch queue onto a kernel tree with deterministic commits.

  scripts/replay.py <kernel-tree> [--flavor <flavor>] [--fetch <url>]... [--fetch-base-url]
                    [--branch <branch>] [--tag <tag>]

The kernel tree must be a clean git worktree. If it lacks BASE_COMMIT from
base.conf, --fetch fetches BASE_TAG with --depth 1 from the first URL that has
it (--fetch-base-url tries BASE_URL from base.conf last); a missing or empty
directory is initialized first. The tool then checks out BASE_COMMIT
(detached HEAD) and applies each patch in series sequentially using git am,
followed with --flavor by each patch in flavors/<flavor>/series,
without a three-way fallback: a three-way merge needs the blobs a patch was
made against, which only some clones have, so every patch must apply cleanly
on top of the previous ones.

This repository must be a full clone: patch dates come from its history, and
in a shallow clone every patch would get the date of the newest commit.

Replaying the same queue commit always yields identical commit hashes:
- The committer is always github-actions[bot], wherever the replay runs, so a
  local replay reproduces the commits that CI tags. Authors come from the
  patches.
- Each patch's author date and committer date are set to the timestamp of the
  last commit in this repository that modified that patch file, so editing a
  patch leaves all preceding commit hashes unchanged.
- git runs without the system and global configuration and without hooks, and
  every git am and git commit option that changes the result is given
  explicitly, so settings such as am.threeWay, apply.whitespace,
  commit.cleanup, commit.gpgSign or a commit-msg hook have no effect.
A "Patch: <patch-path>" trailer is appended to each commit to record its source.

--flavor: also apply this flavor's series after the common one (flavors/<name>/:
  patches that only one target needs, such as android). Without it, only the
  common series is applied.
--branch: point this branch of the kernel tree at the result, moving it if it
  already exists.
--tag: tag the result with this name. CI uses <tree branch>-<first 12
  characters of the queue commit>, e.g. linux-7.4.y-gaokun-android-ad6047955a7c.
KernelSU is not kept in this repository and is integrated by the build flow.
Uses git and the Python standard library.
"""
import argparse
import os
import re
import sys
from pathlib import Path

from common import ROOT, GitError, git, last_change, read_conf, replay_series

# The identity GitHub Actions commits with. It is part of every commit hash, so
# it is fixed here instead of taken from the local git configuration.
COMMITTER_NAME = "github-actions[bot]"
COMMITTER_EMAIL = "41898282+github-actions[bot]@users.noreply.github.com"

# Settings that change checked-out or applied content or commit objects, pinned
# against the kernel tree's own .git/config for every git command run there.
PINNED = ["-c", f"core.hooksPath={os.devnull}", "-c", "i18n.commitEncoding=UTF-8",
          "-c", "core.autocrlf=false", "-c", "core.safecrlf=false"]
AM = ["am", "-q", "--no-3way", "--whitespace=nowarn", "--no-ignore-whitespace",
      "--no-gpg-sign", "--no-keep-cr", "--no-message-id", "--no-scissors", "--no-verify",
      "--ignore-date"]
AMEND = ["commit", "-q", "--amend", "--no-verify", "--no-gpg-sign", "--cleanup=whitespace"]


def die(msg):
    sys.exit(f"replay: error: {msg}")


def is_toplevel(tree):
    """Whether tree is the top of a git worktree, not a directory inside another one."""
    r = git(tree, "rev-parse", "--show-toplevel", check=False)
    return r.returncode == 0 and Path(r.stdout.strip()).resolve() == tree


def add_trailer(message, trailer):
    """message with the trailer appended to its last paragraph, or after it as a new
    paragraph when that paragraph does not end in a trailer. Done here rather than
    by git interpret-trailers, which ends a message at a line starting with "---"
    and reformats existing trailers, differently across git versions. check.py
    makes every patch end in a trailer block (Origin:, Upstream-Status:)."""
    lines = message.rstrip(b"\n").split(b"\n")
    sep = b"\n" if re.match(rb"[A-Za-z0-9-]+:", lines[-1]) else b"\n\n"
    return b"\n".join(lines) + sep + trailer.encode() + b"\n"


def fetch_base(tree, urls, base):
    if not tree.exists() or (tree.is_dir() and not any(tree.iterdir())):
        tree.mkdir(parents=True, exist_ok=True)
        git(tree, "init", "-q")
    elif not is_toplevel(tree):
        die(f"{tree} is neither the top of a git worktree nor an empty directory")
    if not git(tree, "cat-file", "-e", f"{base['BASE_COMMIT']}^{{commit}}", check=False).returncode:
        return
    # Fetch only the baseline into a new or already shallow repository; a
    # full clone stays full.
    empty = not git(tree, "rev-list", "-n1", "--all").stdout.strip()
    shallow = git(tree, "rev-parse", "--is-shallow-repository").stdout.strip() == "true"
    depth = ["--depth", "1"] if empty or shallow else []
    tag = base["BASE_TAG"]
    for url in urls:
        r = git(tree, "ls-remote", "--exit-code", url, f"refs/tags/{tag}", check=False, isolated=False)
        if r.returncode == 0:
            print(f"Fetching {tag} from {url}")
            git(tree, "fetch", "-q", *depth, "--no-tags", url, f"refs/tags/{tag}:refs/tags/{tag}",
                isolated=False)
            return
        if r.returncode != 2:
            print(f"replay: warning: cannot list {url}: {r.stderr.strip()}", file=sys.stderr)
    die(f"none of {', '.join(urls)} has the tag {tag}")


def main():
    ap = argparse.ArgumentParser(description="Replay the patch queue onto a kernel tree")
    ap.add_argument("tree")
    ap.add_argument("--flavor", metavar="NAME")
    ap.add_argument("--fetch", action="append", default=[], metavar="URL")
    ap.add_argument("--fetch-base-url", action="store_true")
    ap.add_argument("--branch")
    ap.add_argument("--tag", metavar="TAG")
    a = ap.parse_args()

    tree = Path(a.tree).resolve()
    if tree == ROOT or ROOT in tree.parents:
        die(f"{tree} is this patch queue repository, not a kernel tree")

    def tgit(*args, **kw):
        return git(tree, *PINNED, *args, **kw)

    if git(ROOT, "rev-parse", "--is-shallow-repository").stdout.strip() == "true":
        die(f"{ROOT} is a shallow clone: patch dates come from its history, "
            "fetch it in full first ('git fetch --unshallow', or fetch-depth: 0 in GitHub Actions)")
    if git(ROOT, "status", "--porcelain", "--", "series", "base.conf", "patches",
           ":(glob)flavors/*/series", ":(glob)flavors/*/patches").stdout:
        die("patch queue has uncommitted changes: commit timestamps are replay inputs, please commit first")
    base = read_conf()
    try:
        series = replay_series(a.flavor)
    except ValueError as e:
        die(str(e))
    dates = {}
    for rel in series:
        if (ROOT / rel).is_symlink() or not (ROOT / rel).is_file():
            die(f"{rel} is not a regular file")
        dates[rel] = last_change(rel)
        if not dates[rel]:
            die(f"no commit history found for {rel}")

    urls = a.fetch + ([base["BASE_URL"]] if a.fetch_base_url else [])
    if urls:
        fetch_base(tree, urls, base)
    if not is_toplevel(tree):
        die(f"{tree} is not the top of a git worktree")
    for state in ("rebase-apply", "rebase-merge"):
        path = tgit("rev-parse", "--git-path", state).stdout.strip()
        if (tree / path).exists():
            die(f"{tree} has an unfinished git am or rebase ({path}); "
                f"run 'git -C {tree} am --abort' or 'git -C {tree} rebase --abort' first")
    if tgit("status", "--porcelain").stdout:
        die(f"{tree} has uncommitted changes")
    if tgit("cat-file", "-e", f"{base['BASE_COMMIT']}^{{commit}}", check=False).returncode:
        die(f"{tree} does not contain baseline {base['BASE_TAG']} ({base['BASE_COMMIT']})")
    r = tgit("rev-parse", "-q", "--verify", f"refs/tags/{base['BASE_TAG']}^{{commit}}", check=False)
    if r.returncode == 0 and r.stdout.strip() != base["BASE_COMMIT"]:
        die(f"tag {base['BASE_TAG']} is {r.stdout.strip()} in {tree}, but base.conf says {base['BASE_COMMIT']}")

    tgit("checkout", "-q", "--detach", base["BASE_COMMIT"])
    for n, rel in enumerate(series, 1):
        date = f"@{dates[rel]} +0000"
        env = {"GIT_COMMITTER_NAME": COMMITTER_NAME, "GIT_COMMITTER_EMAIL": COMMITTER_EMAIL,
               "GIT_COMMITTER_DATE": date, "GIT_AUTHOR_DATE": date}
        r = tgit(*AM, str(ROOT / rel), env=env, check=False)
        if r.returncode:
            die(f"failed to apply patch {n}/{len(series)}: {rel}\n{(r.stdout + r.stderr).strip()}\n"
                f"Regenerate the patch against the tree the previous patches produce.\n"
                f"Kernel tree left mid-am; run 'git -C {tree} am --abort' to abort")
        # --ignore-date sets the author date to the current time; override it with the
        # deterministic date, and add the Patch: trailer without git's trailer configuration.
        raw = tgit("cat-file", "commit", "HEAD", text=False).stdout
        message = add_trailer(raw.split(b"\n\n", 1)[1], f"Patch: {rel}")
        tgit(*AMEND, f"--date={date}", "-F", "-", input=message, text=False, env=env)

    head = tgit("rev-parse", "HEAD").stdout.strip()
    queue = git(ROOT, "rev-parse", "HEAD").stdout.strip()
    if a.branch:
        tgit("branch", "-f", a.branch, head)
    if a.tag:
        tgit("tag", "--no-sign", "-f", a.tag, head)
    print(f"Replay complete: {len(series)} patches" + (f" (flavor {a.flavor})" if a.flavor else ""))
    print(f"  queue {queue[:12]}, baseline {base['BASE_TAG']}")
    print(f"  HEAD  {head}")
    print(f"  tree  {tgit('rev-parse', 'HEAD^{tree}').stdout.strip()}")


if __name__ == "__main__":
    try:
        main()
    except GitError as e:
        die(str(e))
