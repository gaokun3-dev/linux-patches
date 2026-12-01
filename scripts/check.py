#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Check the patch queue against the rules in AGENTS.md.

  scripts/check.py

- base.conf defines BASE_TAG, BASE_COMMIT (40 hex digits) and BASE_URL.
- series and patches/ match one to one, without duplicates, and patches/ holds
  only patches/<subsystem>/NNNN-<topic>.patch files.
- Within a subsystem, numbers are unique and series lists them in ascending
  order.
- No kernel file is changed by patches from two subsystems.
- Each patch starts with exactly two headers, "From: Name <address>" and
  "Subject: [PATCH] <subsystem>: <summary>", so no "From <sha>" line, no
  "Date:" and no "[PATCH N/M]". The address must not be a placeholder.
- The last paragraph of the commit message carries exactly one Origin: and one
  Upstream-Status: trailer with an allowed value.
- The commit message and the added lines contain no CJK text.

Prints every problem found and exits with status 1 if there is any.
Uses only the Python standard library.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

NAME_RE = re.compile(r"^(\d{4})-[A-Za-z0-9._+-]+\.patch$")
AUTHOR_RE = re.compile(r"^(?P<name>[^<>]*\S)\s+<(?P<local>[^<>@\s]+)@(?P<domain>[^<>@\s]+)>$")
SUBJECT_RE = re.compile(r"^\[PATCH\] \S.*: \S")
ORIGIN_RE = re.compile(r"^(local|(backport|other), \S.*)$")
STATUS_RE = re.compile(r"^(Pending|(Submitted|Backport|Inappropriate) \[[^\]]+\])$")
CJK_RE = re.compile("[　-〿぀-ヿ㐀-䶿一-鿿豈-﫿＀-￯]")
PLACEHOLDER_DOMAINS = {"example.com", "example.net", "example.org", "localhost", "localdomain"}
PLACEHOLDER_TLDS = {"example", "invalid", "local", "localdomain", "localhost", "test"}


class Problems:
    def __init__(self):
        self.items = []

    def add(self, where, msg):
        self.items.append(f"{where}: {msg}")


def check_base_conf(p):
    path = ROOT / "base.conf"
    if not path.is_file():
        p.add("base.conf", "missing")
        return
    conf = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            conf[k.strip()] = v.strip()
    for key in ("BASE_TAG", "BASE_COMMIT", "BASE_URL"):
        if not conf.get(key):
            p.add("base.conf", f"{key} is not set")
    if conf.get("BASE_COMMIT") and not re.fullmatch(r"[0-9a-f]{40}", conf["BASE_COMMIT"]):
        p.add("base.conf", "BASE_COMMIT is not a full 40-digit commit hash")


def read_series(p):
    path = ROOT / "series"
    if not path.is_file():
        p.add("series", "missing")
        return []
    entries = []
    seen = set()
    for n, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line in seen:
            p.add(f"series:{n}", f"{line} is listed twice")
            continue
        seen.add(line)
        entries.append((n, line))
    return entries


def check_layout(p, entries):
    """Check series against patches/ and return the series paths that exist, in order."""
    listed = {rel for _, rel in entries}
    on_disk = {str(f.relative_to(ROOT)) for f in (ROOT / "patches").rglob("*")
               if f.is_file() or f.is_symlink()}
    for rel in sorted(on_disk - listed):
        p.add(rel, "not listed in series")
    order = []
    last = {}
    for n, rel in entries:
        parts = rel.split("/")
        if len(parts) != 3 or parts[0] != "patches":
            p.add(f"series:{n}", f"{rel} is not patches/<subsystem>/<file>")
            continue
        if rel not in on_disk:
            p.add(f"series:{n}", f"{rel} does not exist")
            continue
        m = NAME_RE.match(parts[2])
        if not m:
            p.add(rel, "file name is not NNNN-<topic>.patch")
            continue
        sub, num = parts[1], int(m.group(1))
        if sub in last and num <= last[sub][0]:
            p.add(f"series:{n}", f"{rel} comes after {last[sub][1]} but is not numbered higher")
        last[sub] = (num, rel)
        order.append(rel)
    return order


def split_patch(text):
    """Return (header lines, message lines, diff lines), or None without a "---" separator."""
    lines = text.split("\n")
    try:
        blank = lines.index("")
        sep = lines.index("---", blank)
    except ValueError:
        return None
    return lines[:blank], lines[blank + 1:sep], lines[sep + 1:]


def check_headers(p, rel, headers):
    names = ["From <sha>" if re.match(r"From [0-9a-f]{40} ", h) else h.split(":", 1)[0]
             for h in headers if not h.startswith((" ", "\t"))]
    if names != ["From", "Subject"]:
        p.add(rel, f"headers are {', '.join(names) or 'missing'}; expected only From: and Subject:")
    values = {}
    current = None
    for h in headers:
        if h.startswith((" ", "\t")) and current:
            values[current] += " " + h.strip()
        elif ":" in h:
            current, v = h.split(":", 1)
            values[current] = v.strip()
    author = values.get("From")
    if author is not None:
        m = AUTHOR_RE.match(author)
        if not m:
            p.add(rel, f"author {author!r} is not 'Name <address>'")
        else:
            domain = m.group("domain").lower()
            if (domain in PLACEHOLDER_DOMAINS or "." not in domain
                    or domain.rsplit(".", 1)[1] in PLACEHOLDER_TLDS):
                p.add(rel, f"author address {m.group('local')}@{m.group('domain')} is a placeholder")
    subject = values.get("Subject")
    if subject is not None and not SUBJECT_RE.match(subject):
        p.add(rel, f"subject {subject!r} is not '[PATCH] <subsystem>: <summary>'")


def check_trailers(p, rel, message):
    while message and message[-1] == "":
        message = message[:-1]
    start = len(message)
    while start > 0 and message[start - 1] != "":
        start -= 1
    last_paragraph = message[start:]
    for key, value_re in (("Origin", ORIGIN_RE), ("Upstream-Status", STATUS_RE)):
        everywhere = [l for l in message if l.startswith(key + ":")]
        in_trailers = [l for l in last_paragraph if l.startswith(key + ":")]
        if len(everywhere) != 1 or len(in_trailers) != 1:
            p.add(rel, f"needs exactly one {key}: trailer in the last paragraph of the message "
                       f"(found {len(everywhere)}, {len(in_trailers)} in the last paragraph)")
            continue
        value = in_trailers[0].split(":", 1)[1].strip()
        if not value_re.match(value):
            p.add(rel, f"{key}: {value!r} is not an allowed value")


def check_patch(p, rel, files_by_sub):
    text = (ROOT / rel).read_text(encoding="utf-8", errors="replace")
    parts = split_patch(text)
    if parts is None:
        p.add(rel, "no header block and '---' separator found")
        return
    headers, message, diff = parts
    check_headers(p, rel, headers)
    check_trailers(p, rel, message)
    for line in headers + message:
        if CJK_RE.search(line):
            p.add(rel, f"commit message contains CJK text: {line.strip()[:60]!r}")
            break
    files = set()
    git_headers = 0
    for i, line in enumerate(diff):
        if line.startswith("diff --git "):
            git_headers += 1
            m = re.fullmatch(r"diff --git a/(\S+) b/(\S+)", line)
            if not m:
                p.add(rel, f"cannot parse {line!r}")
                continue
            files.update(m.groups())
        elif (line.startswith("--- ") and i + 1 < len(diff) and diff[i + 1].startswith("+++ ")):
            # File names of every hunk set, so a plain unified diff is checked too.
            for name in (line[4:], diff[i + 1][4:]):
                name = name.split("\t")[0]
                if name.startswith(("a/", "b/")):
                    files.add(name[2:])
        elif line.startswith("+") and not line.startswith("+++ ") and CJK_RE.search(line):
            p.add(rel, f"added line contains CJK text: {line[1:].strip()[:60]!r}")
    if not files:
        p.add(rel, "changes no files")
    elif not git_headers:
        p.add(rel, "diff is not in git format (no 'diff --git' lines); regenerate it with git format-patch")
    sub = rel.split("/")[1]
    for f in files:
        files_by_sub.setdefault(f, {}).setdefault(sub, []).append(rel)


def main():
    if len(sys.argv) > 1:
        sys.exit(__doc__.strip())
    p = Problems()
    check_base_conf(p)
    order = check_layout(p, read_series(p))
    files_by_sub = {}
    for rel in order:
        check_patch(p, rel, files_by_sub)
    for f, subs in sorted(files_by_sub.items()):
        if len(subs) > 1:
            users = "; ".join(f"{s}: {', '.join(Path(r).name for r in rels)}" for s, rels in sorted(subs.items()))
            p.add(f, f"changed by more than one subsystem ({users})")
    if p.items:
        print("\n".join(p.items), file=sys.stderr)
        sys.exit(f"check: {len(p.items)} problem(s)")
    print(f"check: {len(order)} patches OK")


if __name__ == "__main__":
    main()
