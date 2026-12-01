# SPDX-License-Identifier: GPL-2.0-only
"""Helpers shared by replay.py, refresh.py and check.py.

Every git command runs without the system and global git configuration and
without environment overrides, so results do not depend on the machine;
network access (fetching the baseline) is the exception. A
repository's own .git/config still applies; options that change results are
also passed explicitly where they are used.
"""
import os
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

GIT_ENV = {k: v for k, v in os.environ.items()
           if not k.startswith("GIT_CONFIG") and k not in ("GIT_DIFF_OPTS", "GIT_EXTERNAL_DIFF")}
GIT_ENV.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_ATTR_NOSYSTEM="1")


def git(cwd, *args, env=None, input=None, check=True, text=True, isolated=True):
    """Run git in cwd. Returns CompletedProcess; raises GitError on failure if check.

    With text, output is decoded as UTF-8, with invalid bytes replaced. Without
    isolated, git uses the full configuration: for network access, where proxy,
    URL rewriting and credential settings matter and the result is verified.
    """
    enc = {"encoding": "utf-8", "errors": "replace"} if text else {}
    r = subprocess.run(["git", *args], cwd=cwd, capture_output=True, input=input,
                       env=dict(GIT_ENV if isolated else os.environ, **(env or {})), **enc)
    if check and r.returncode:
        out = r.stdout + r.stderr
        if not text:
            out = out.decode("utf-8", "replace")
        raise GitError(f"git {' '.join(args)} failed in {cwd}:\n{out.strip()}")
    return r


class GitError(Exception):
    pass


def read_conf(path=None):
    """KEY=value lines of base.conf; blank lines and # comments are skipped."""
    conf = {}
    for line in (path or ROOT / "base.conf").read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            conf[k.strip()] = v.strip()
    return conf


def read_series():
    """(line number, path) for each entry of series; blank lines and # comments are skipped."""
    out = []
    for n, raw in enumerate((ROOT / "series").read_text(encoding="utf-8").splitlines(), 1):
        line = raw.strip()
        if line and not line.startswith("#"):
            out.append((n, line))
    return out


def last_change(rel):
    """Unix timestamp of the last commit in this repository that changed rel, or None."""
    ts = git(ROOT, "log", "-1", "--no-show-signature", "--format=%ct", "--", str(rel)).stdout.strip()
    return ts or None


def patchbreak(line):
    """Whether git mailinfo ends a commit message at this line (see patchbreak() in mailinfo.c)."""
    if line.startswith(("diff -", "Index: ")):
        return True
    if line.startswith("---"):
        if len(line) > 4 and line[3] == " " and not line[4].isspace():
            return True
        return line[3:].strip() == ""
    return False


def mailinfo(data):
    """What git am records from a patch file: dict(author, email, subject, message).

    message is the list of body lines, before git am's whitespace cleanup.
    """
    with tempfile.TemporaryDirectory(prefix="lp-mailinfo-") as d:
        msg, patch = Path(d, "msg"), Path(d, "patch")
        r = git(d, "mailinfo", "-u", "--no-scissors", str(msg), str(patch), input=data, text=False)
        info = {}
        for line in r.stdout.decode("utf-8", "replace").splitlines():
            k, _, v = line.partition(": ")
            info[k.lower()] = v
        body = msg.read_bytes().decode("utf-8", "replace").split("\n")
    return {"author": info.get("author", ""), "email": info.get("email", ""),
            "subject": info.get("subject", ""), "message": body}


def stripspace(lines):
    """Lines as git stores a commit message: trailing spaces and repeated blank lines removed."""
    out = []
    for line in (l.rstrip() for l in lines):
        if line or (out and out[-1]):
            out.append(line)
    while out and not out[-1]:
        out.pop()
    return out

