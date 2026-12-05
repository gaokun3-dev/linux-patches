# SPDX-License-Identifier: GPL-2.0-only
"""Helpers shared by replay.py, refresh.py and check.py.

Every git command runs without the system and global git configuration, without
any GIT_* variable from the caller and without replace refs, so results do not
depend on the machine. Only the caller's safe.directory entries are kept, and
the global attributes file is ignored too.
Network access (fetching the baseline) is the exception. A repository's own
.git/config still applies; options that change results are also passed
explicitly where they are used.
"""
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# Variables that point git at another repository, index or object store.
REPO_ENV = ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
            "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_COMMON_DIR", "GIT_NAMESPACE",
            "GIT_SHALLOW_FILE", "GIT_ATTR_SOURCE", "GIT_REPLACE_REF_BASE", "GIT_GRAFT_FILE")

GIT_ENV = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
GIT_ENV.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_ATTR_NOSYSTEM="1",
               GIT_NO_REPLACE_OBJECTS="1", GIT_TERMINAL_PROMPT="0")
NET_ENV = {k: v for k, v in os.environ.items() if k not in REPO_ENV}
NET_ENV["GIT_TERMINAL_PROMPT"] = "0"


# git 2.41 added --default-prefix; GIT_CONFIG_GLOBAL needs 2.32.
MIN_GIT = (2, 41)
_v = subprocess.run(["git", "--version"], capture_output=True, text=True, env=NET_ENV).stdout
_m = re.search(r"(\d+)\.(\d+)", _v)
if not _m or tuple(map(int, _m.groups())) < MIN_GIT:
    sys.exit(f"git {_v.strip() or 'not found'}: version {'.'.join(map(str, MIN_GIT))} or later is required")


def _isolated_options():
    """-c options for isolated git: the caller's safe.directory entries, which only
    the system and global configuration may set, and no global attributes file
    (git reads ~/.config/git/attributes even without a global configuration)."""
    out = []
    for scope in ("--system", "--global"):
        r = subprocess.run(["git", "config", "--includes", scope, "--get-all", "safe.directory"],
                           capture_output=True, text=True, env=NET_ENV)
        if r.returncode == 0:
            out += [a for d in r.stdout.splitlines() for a in ("-c", f"safe.directory={d}")]
    return out + ["-c", f"core.attributesFile={os.devnull}"]


ISOLATED = _isolated_options()


def git(cwd, *args, env=None, input=None, check=True, text=True, isolated=True):
    """Run git in cwd. Returns CompletedProcess; raises GitError on failure if check.

    With text, output is decoded as UTF-8, with invalid bytes replaced. Without
    isolated, git uses the full configuration: for network access, where proxy,
    URL rewriting and credential settings matter and the result is verified.
    """
    enc = {"encoding": "utf-8", "errors": "replace"} if text else {}
    cmd = ["git", *ISOLATED, *args] if isolated else ["git", *args]
    r = subprocess.run(cmd, cwd=cwd, capture_output=True, input=input,
                       env=dict(GIT_ENV if isolated else NET_ENV, **(env or {})), **enc)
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


FLAVOR_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")


def flavors():
    """Names of the flavors: the directories under flavors/ that have a series file."""
    d = ROOT / "flavors"
    if not d.is_dir():
        return []
    return sorted(f.name for f in d.iterdir() if f.is_dir() and (f / "series").is_file())


def series_file(flavor=None):
    """The common series, or flavors/<flavor>/series."""
    return ROOT / "series" if flavor is None else ROOT / "flavors" / flavor / "series"


def read_series(flavor=None):
    """(line number, path) for each entry of the common series, or of the flavor's series;
    blank lines and # comments are skipped."""
    out = []
    for n, raw in enumerate(series_file(flavor).read_text(encoding="utf-8").splitlines(), 1):
        line = raw.strip()
        if line and not line.startswith("#"):
            out.append((n, line))
    return out


def replay_series(flavor=None):
    """The patches a replay applies, in order: the common series, then the flavor's.
    Raises ValueError for an unknown flavor."""
    if flavor is not None and (not FLAVOR_RE.match(flavor) or flavor not in flavors()):
        raise ValueError(f"unknown flavor {flavor!r} (flavors: {', '.join(flavors()) or 'none'})")
    out = [rel for _, rel in read_series()]
    if flavor is not None:
        out += [rel for _, rel in read_series(flavor)]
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

