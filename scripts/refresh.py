#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Export patches again from the commits of a replayed kernel tree.

  scripts/refresh.py <kernel-tree> [--rev <rev>] (--all | <patch>...)

Replaces everything from the "---" separator on in each patch file with the
git format-patch output of its commit in <kernel-tree>, between BASE_COMMIT
and <rev> (default HEAD). The From:/Subject: headers and the commit message
in the patch file are kept: edit those in the patch file itself.

A patch's commit is the one whose Patch: trailer names it, as replay.py
writes. Commits without the trailer, for example from a manual
`git am -3` of the series onto a new baseline, are matched by subject.

Typical uses:
- Change a patch: replay the queue, amend its commit in the kernel tree
  (keeping the Patch: trailer), then refresh that patch.
- Move to a new baseline: update base.conf, apply the series to the new
  baseline with `git am -3` (resolving conflicts), then refresh --all.

The diff options are fixed here, so the output does not depend on the
local git configuration. Uses only the Python standard library.
"""
import argparse
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# Options that shape the diff, pinned against user configuration.
CONFIG = ["-c", "diff.noprefix=false", "-c", "diff.mnemonicPrefix=false",
          "-c", "diff.suppressBlankEmpty=false", "-c", "diff.relative=false"]
FORMAT = ["--no-numbered", "--no-signature", "--abbrev=12", "--diff-algorithm=myers",
          "--indent-heuristic", "-U3", "--inter-hunk-context=0", "-M", "-O/dev/null"]


def die(msg):
    sys.exit(f"refresh: error: {msg}")


def git(cwd, *args):
    r = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True)
    if r.returncode:
        die(f"git {' '.join(args)} failed in {cwd}:\n{(r.stdout + r.stderr).strip()}")
    return r.stdout


def read_conf(path):
    conf = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            conf[k.strip()] = v.strip()
    return conf


def split_patch(text):
    """Return (lines before the "---" separator, lines from it on)."""
    lines = text.split("\n")
    try:
        sep = lines.index("---", lines.index(""))
    except ValueError:
        return None
    return lines[:sep], lines[sep:]


def patch_subject(head):
    """The Subject: of a patch file without "[PATCH] ", unfolded."""
    out, inside = [], False
    for line in head:
        if line == "":
            break
        if line.startswith("Subject:"):
            inside = True
            out.append(line[len("Subject:"):].strip())
        elif inside and line.startswith((" ", "\t")):
            out.append(line.strip())
        else:
            inside = False
    s = " ".join(out)
    return s[len("[PATCH] "):] if s.startswith("[PATCH] ") else s


def normalize(lines):
    lines = [l.rstrip() for l in lines]
    while lines and not lines[-1]:
        lines.pop()
    return lines


def patch_message(head):
    """Subject and body of a patch file, as git am would commit them."""
    body = head[head.index("") + 1:]
    return normalize([patch_subject(head), ""] + body)


def commit_message(tree, sha):
    """Message of a replayed commit without the Patch: trailer replay.py adds."""
    lines = git(tree, "log", "-1", "--format=%B", sha).split("\n")
    return normalize([l for l in lines if not l.startswith("Patch: ")])


def to_rel(arg):
    p = Path(arg)
    p = (p if p.is_absolute() else Path.cwd() / p).resolve()
    try:
        return str(p.relative_to(ROOT))
    except ValueError:
        die(f"{arg} is not inside {ROOT}")


def main():
    ap = argparse.ArgumentParser(description="Export patches again from a replayed kernel tree")
    ap.add_argument("tree")
    ap.add_argument("--rev", default="HEAD")
    ap.add_argument("--all", action="store_true", help="refresh every patch in series")
    ap.add_argument("patches", nargs="*")
    a = ap.parse_args()
    if a.all == bool(a.patches):
        die("give either --all or one or more patches")

    tree = Path(a.tree).resolve()
    base = read_conf(ROOT / "base.conf")["BASE_COMMIT"]
    tip = git(tree, "rev-parse", "--verify", f"{a.rev}^{{commit}}").strip()
    if subprocess.run(["git", "merge-base", "--is-ancestor", base, tip], cwd=tree).returncode:
        die(f"{a.rev} in {tree} is not based on BASE_COMMIT {base}")

    series = [l.strip() for l in (ROOT / "series").read_text().splitlines()
              if l.strip() and not l.startswith("#")]
    targets = series if a.all else [to_rel(p) for p in a.patches]
    for rel in targets:
        if rel not in series:
            die(f"{rel} is not listed in series")

    by_trailer, by_subject = {}, {}
    log = git(tree, "log", "--format=%H%x00%s%x00%(trailers:key=Patch,valueonly,separator=%x01)%x00",
              "-z", f"{base}..{tip}")
    fields = log.split("\0")
    for i in range(0, len(fields) - 3, 4):
        sha, subject, patch = fields[i].strip(), fields[i + 1], fields[i + 2]
        for rel in filter(None, patch.split("\x01")):
            by_trailer.setdefault(rel.strip(), []).append(sha)
        by_subject.setdefault(subject, []).append(sha)

    changed = 0
    for rel in targets:
        path = ROOT / rel
        parts = split_patch(path.read_text(encoding="utf-8"))
        if parts is None:
            die(f"{rel}: no header block and '---' separator found")
        head, old_diff = parts
        shas = by_trailer.get(rel) or by_subject.get(patch_subject(head), [])
        if len(shas) != 1:
            die(f"{rel}: found {len(shas)} matching commits between BASE_COMMIT and {a.rev}")
        if commit_message(tree, shas[0]) != patch_message(head):
            print(f"refresh: warning: {rel}: the commit message of {shas[0][:12]} differs from the "
                  f"patch file; only the diff is refreshed, edit the message in the patch file",
                  file=sys.stderr)
        out = git(tree, *CONFIG, "format-patch", "-1", "--stdout", *FORMAT, shas[0])
        new = split_patch(out)
        if new is None:
            die(f"{rel}: cannot parse git format-patch output of {shas[0][:12]}")
        if new[1] != old_diff:
            path.write_text("\n".join(head + new[1]), encoding="utf-8")
            changed += 1
            print(f"refreshed {rel} from {shas[0][:12]}")
    print(f"refresh: {changed} of {len(targets)} patches changed")


if __name__ == "__main__":
    main()
