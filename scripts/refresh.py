#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Export patches again from the commits of a replayed kernel tree.

  scripts/refresh.py <kernel-tree> [--rev <rev>] [--force] (--all | <patch>...)

Replaces everything from the "---" separator on in each patch file with the
git format-patch output of its commit in <kernel-tree>, between BASE_COMMIT
and <rev> (default HEAD). The From:/Subject: headers and the commit message
in the patch file are kept: edit those in the patch file itself. A warning
is printed when the commit's author or message differs from the patch file.

A patch's commit is the one whose Patch: trailer names it, as replay.py
writes. Commits without a Patch: trailer, for example from a manual
`git am -3` of the series onto a new baseline, are matched by subject.
refresh.py warns about commits it does not match to any patch, such as a
separate fixup commit: squash those into the patch's commit first.

A commit with a Patch: trailer must have the author date replay.py gave it,
the time of the last commit that changed the patch file. Otherwise the tree
was replayed from an older version of the queue, and refreshing would undo
the newer change; replay again, or use --force if only the queue history
was rewritten. Nothing is written unless every requested patch can be
refreshed.

Typical uses:
- Change a patch: replay the queue, amend its commit in the kernel tree
  (keeping the Patch: trailer), then refresh that patch.
- Move to a new baseline: update base.conf, apply the series to the new
  baseline with `git am -3` (resolving conflicts), then refresh --all.

git runs without the system and global configuration, and the diff options
are given explicitly. Only the kernel tree's own .git/config diff drivers
(diff.<driver>.xfuncname) and $GIT_DIR/info/attributes could still change
the output. Uses git and the Python standard library.
"""
import argparse
import sys
from pathlib import Path

from common import ROOT, GitError, git, last_change, mailinfo, patchbreak, read_conf, read_series, stripspace

PINNED = ["-c", "diff.suppressBlankEmpty=false", "-c", "diff.relative=false",
          "-c", "core.bigFileThreshold=512m", "-c", "core.quotePath=true",
          "-c", "i18n.logOutputEncoding=UTF-8", "-c", "log.showSignature=false"]
FORMAT = ["format-patch", "-1", "--stdout", "--no-numbered", "--no-signature", "--no-notes",
          "--no-base", "--no-attach", "--default-prefix", "--no-relative", "--no-ext-diff",
          "--no-textconv", "--abbrev=12", "--diff-algorithm=myers", "--indent-heuristic",
          "-U3", "--inter-hunk-context=0", "-M", "-l0", "-O/dev/null"]


def die(msg):
    sys.exit(f"refresh: error: {msg}")


def warn(msg):
    print(f"refresh: warning: {msg}", file=sys.stderr)


def split_file(data):
    """Patch file bytes -> (bytes before the "---" separator, bytes from it on)."""
    lines = data.split(b"\n")
    try:
        sep = lines.index(b"---", lines.index(b""))
    except ValueError:
        return None
    return b"\n".join(lines[:sep]), b"\n".join(lines[sep:])


def split_output(data):
    """git format-patch output -> the part from the real "---" separator on.

    The separator is the last "---" line before the first "diff --git" line, so
    a "---" line inside the commit message is not taken for it.
    """
    lines = data.split(b"\n")
    first_diff = next((i for i, l in enumerate(lines) if l.startswith(b"diff --git ")), None)
    if first_diff is None:
        return None
    seps = [i for i in range(first_diff) if lines[i] == b"---"]
    return b"\n".join(lines[seps[-1]:]) if seps else None


def main():
    ap = argparse.ArgumentParser(description="Export patches again from a replayed kernel tree")
    ap.add_argument("tree")
    ap.add_argument("--rev", default="HEAD")
    ap.add_argument("--force", action="store_true", help="skip the author date check")
    ap.add_argument("--all", action="store_true", help="refresh every patch in series")
    ap.add_argument("patches", nargs="*")
    a = ap.parse_args()
    if a.all == bool(a.patches):
        die("give either --all or one or more patches")

    tree = Path(a.tree).resolve()

    def tgit(*args, **kw):
        return git(tree, *PINNED, *args, **kw)

    base = read_conf()["BASE_COMMIT"]
    tip = tgit("rev-parse", "--verify", f"{a.rev}^{{commit}}").stdout.strip()
    if tgit("merge-base", "--is-ancestor", base, tip, check=False).returncode:
        die(f"{a.rev} in {tree} is not based on BASE_COMMIT {base}")

    series = [rel for _, rel in read_series()]
    if a.all:
        targets = series
    else:
        targets = []
        for arg in a.patches:
            p = Path(arg)
            p = (p if p.is_absolute() else Path.cwd() / p).resolve()
            try:
                targets.append(str(p.relative_to(ROOT)))
            except ValueError:
                die(f"{arg} is not inside {ROOT}")
        for rel in targets:
            if rel not in series:
                die(f"{rel} is not listed in series")

    # Commits between BASE_COMMIT and the tip, with their Patch: trailers.
    commits = {}
    log = tgit("log", "-z", f"{base}..{tip}",
               "--format=%H%x00%s%x00%an <%ae>%x00%at%x00%(trailers:key=Patch,valueonly,separator=%x01)%x00").stdout
    fields = log.split("\0")
    for i in range(0, len(fields) - 5, 6):
        sha, subject, author, adate, trailers = (f.strip("\n") for f in fields[i:i + 5])
        commits[sha] = {"subject": subject, "author": author, "date": adate,
                        "patches": [t.strip() for t in trailers.split("\x01") if t.strip()]}
    by_trailer, by_subject = {}, {}
    for sha, c in commits.items():
        for rel in c["patches"]:
            by_trailer.setdefault(rel, []).append(sha)
        if not c["patches"]:
            by_subject.setdefault(c["subject"], []).append(sha)

    # Match every patch in series, so unmatched commits can be reported.
    infos, match, used = {}, {}, set()
    for rel in series:
        data = (ROOT / rel).read_bytes()
        infos[rel] = (data, mailinfo(data))
        shas = by_trailer.get(rel) or by_subject.get(infos[rel][1]["subject"], [])
        match[rel] = shas
        used.update(shas)
    for sha in commits:
        if sha not in used:
            warn(f"commit {sha[:12]} ({commits[sha]['subject']}) matches no patch in series; "
                 "squash it into the patch's commit")

    errors, outputs = [], {}
    for rel in targets:
        data, info = infos[rel]
        shas = match[rel]
        if len(shas) != 1:
            errors.append(f"{rel}: found {len(shas)} matching commits between BASE_COMMIT and {a.rev}")
            continue
        sha, c = shas[0], commits[shas[0]]
        parts = split_file(data)
        if parts is None:
            errors.append(f"{rel}: no header block and '---' separator found")
            continue
        if rel in c["patches"] and not a.force:
            expected = last_change(rel)
            if expected and c["date"] != expected:
                errors.append(f"{rel}: commit {sha[:12]} has author date {c['date']}, but the patch "
                              f"last changed at {expected}: the tree was replayed from an older "
                              "queue; replay again (or --force)")
                continue
        if c["author"] != f"{info['author']} <{info['email']}>":
            warn(f"{rel}: the author of {sha[:12]} is {c['author']}; edit From: in the patch file "
                 "if that is intended")
        message = tgit("log", "-1", "--format=%B", sha).stdout.split("\n")
        message = stripspace(message)
        if message and message[-1] == f"Patch: {rel}":
            message.pop()
        if any(patchbreak(l) for l in message):
            warn(f"{rel}: the message of {sha[:12]} has a line git am would end the message at")
        if stripspace(message) != stripspace([info["subject"], ""] + info["message"]):
            warn(f"{rel}: the message of {sha[:12]} differs from the patch file; only the diff is "
                 "refreshed, edit the message in the patch file")
        out = split_output(tgit(*FORMAT, sha, text=False).stdout)
        if out is None:
            errors.append(f"{rel}: cannot find the diff in git format-patch output of {sha[:12]}")
            continue
        if out != parts[1]:
            outputs[rel] = parts[0] + b"\n" + out
    if errors:
        die("nothing written:\n" + "\n".join(errors))
    for rel, data in outputs.items():
        (ROOT / rel).write_bytes(data)
        print(f"refreshed {rel}")
    print(f"refresh: {len(outputs)} of {len(targets)} patches changed")


if __name__ == "__main__":
    try:
        main()
    except GitError as e:
        die(str(e))
