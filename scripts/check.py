#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Check the patch queue against the rules in AGENTS.md.

  scripts/check.py

- base.conf has BASE_TAG, BASE_COMMIT (40 hex digits) and BASE_URL.
- series and patches/ match one to one, without duplicates, and patches/ holds
  only patches/<subsystem>/NNNN-<topic>.patch files; so do flavors/<flavor>/series
  and flavors/<flavor>/patches/ for each flavor.
- Within a subsystem, numbers are unique across the common series and all
  flavors, and each series lists them in ascending order.
- No kernel file is changed by patches from two subsystems, in the common
  series and in the common series plus any one flavor.
- Each patch starts with exactly two headers, "From:" and "Subject: [PATCH]
  <subsystem>: <summary>": no "From <sha>" line, no "Date:", no MIME headers,
  no "[PATCH N/M]".
- What git am records matches the headers: author, subject and the whole
  commit message, with no in-body headers and no line that ends the message
  early. The author's address is not a placeholder.
- git's trailer parser finds exactly one Origin: and one Upstream-Status:
  trailer with an allowed value.
- Headers and message are UTF-8, as are added lines, and contain no CJK text.
- Diffs are in git format and not binary; patch files are regular files with
  mode 100644.

Uses git and the Python standard library. Prints every problem found and exits
with status 1 if there is any.
"""
import email.header
import email.utils
import re
import sys
from pathlib import Path

from common import FLAVOR_RE, ROOT, flavors, git, mailinfo, patchbreak, read_series, stripspace

NAME_RE = re.compile(r"^(\d{4})-[A-Za-z0-9._+-]+\.patch$")
ADDRESS_RE = re.compile(r"^[^<>@\s]+@(?P<domain>[^<>@\s]+)$")
SUBJECT_RE = re.compile(r"^\[PATCH\] \S.*: \S")
ORIGIN_RE = re.compile(r"^(local|(backport|other), \S.*)$")
STATUS_RE = re.compile(r"^(Pending|(Submitted|Backport|Inappropriate) \[[^\]]+\])$")
CJK_RE = re.compile(
    "[ᄀ-ᇿ⺀-⿟　-〿぀-ヿ㄀-ㄯ㄰-㆏"
    "ㆠ-ㇿ㈀-㏿㐀-䶿一-鿿ꥠ-꥿가-퟿"
    "豈-﫿︰-﹏＀-￯\U00020000-\U0003ffff]")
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
    for n, line in enumerate(path.read_bytes().decode("utf-8", "replace").split("\n"), 1):
        if not line or line.startswith("#"):
            continue
        m = re.fullmatch(r"([A-Z_]+)=(\S+)", line)
        if not m:
            p.add(f"base.conf:{n}", "not a KEY=value line (no spaces, no CR)")
            continue
        conf[m.group(1)] = m.group(2)
    for key in ("BASE_TAG", "BASE_COMMIT", "BASE_URL"):
        if not conf.get(key):
            p.add("base.conf", f"{key} is not set")
    if conf.get("BASE_COMMIT") and not re.fullmatch(r"[0-9a-f]{40}", conf["BASE_COMMIT"]):
        p.add("base.conf", "BASE_COMMIT is not a full 40-digit commit hash")


def check_layout(p):
    """Check each series against its patches/ directory. Returns {flavor: series paths
    that exist, in order}, with None for the common series."""
    d = ROOT / "flavors"
    if d.is_symlink() or (d.exists() and not d.is_dir()):
        p.add("flavors", "must be a directory")
    elif d.exists():
        for f in sorted(d.iterdir()):
            rel = str(f.relative_to(ROOT))
            if not f.is_dir() or f.is_symlink():
                p.add(rel, "flavors/ holds only flavor directories")
            elif not FLAVOR_RE.match(f.name):
                p.add(rel, "flavor names are lower-case letters, digits and '-'")
            elif not (f / "series").is_file():
                p.add(rel, "has no series file")
            else:
                for e in sorted(f.iterdir()):
                    if e.name == "series" and e.is_file() and not e.is_symlink():
                        continue
                    if e.name in ("patches", "config") and e.is_dir() and not e.is_symlink():
                        continue
                    p.add(str(e.relative_to(ROOT)), f"flavors/{f.name}/ holds only series, patches/ and config/")
    # Patches must be plain files: a symlink's target is outside what a queue
    # commit records, so it would change replays without changing the queue.
    for line in git(ROOT, "ls-files", "-s", "--", "patches", "flavors").stdout.splitlines():
        mode, _, rest = line.partition(" ")
        rel = rest.split("\t", 1)[1]
        if re.match(r"(patches|flavors/[^/]+/patches)(/|$)", rel) and mode != "100644":
            p.add(rel, f"is committed with mode {mode}; patches must be 100644")
    out = {}
    numbers = {}
    for flavor in [None] + [f for f in flavors() if FLAVOR_RE.match(f)]:
        prefix = "" if flavor is None else f"flavors/{flavor}/"
        label = f"{prefix}series"
        entries = read_series(flavor)
        pdir = ROOT / prefix / "patches"
        on_disk = {str(f.relative_to(ROOT)) for f in pdir.rglob("*")
                   if f.is_file() or f.is_symlink()} if pdir.is_dir() else set()
        for rel in sorted(on_disk - {rel for _, rel in entries}):
            p.add(rel, f"not listed in {label}")
        for rel in sorted(on_disk):
            if (ROOT / rel).is_symlink():
                p.add(rel, "is a symlink; patches must be regular files")
        seen = set()
        order = []
        last = {}
        for n, rel in entries:
            if rel in seen:
                p.add(f"{label}:{n}", f"{rel} is listed twice")
                continue
            seen.add(rel)
            parts = rel[len(prefix):].split("/") if rel.startswith(prefix) else []
            if len(parts) != 3 or parts[0] != "patches":
                p.add(f"{label}:{n}", f"{rel} is not {prefix}patches/<subsystem>/<file>")
                continue
            if rel not in on_disk:
                p.add(f"{label}:{n}", f"{rel} does not exist")
                continue
            m = NAME_RE.match(parts[2])
            if not m:
                p.add(rel, "file name is not NNNN-<topic>.patch")
                continue
            sub, num = parts[1], int(m.group(1))
            if sub in last and num <= last[sub][0]:
                p.add(f"{label}:{n}", f"{rel} comes after {last[sub][1]} but is not numbered higher")
            last[sub] = (num, rel)
            if (sub, num) in numbers:
                p.add(rel, f"has the number of {numbers[sub, num]}: a subsystem's numbers are "
                      "shared by the common series and all flavors")
            numbers[sub, num] = rel
            order.append(rel)
        out[flavor] = order
    return out


def decode_header(value):
    return str(email.header.make_header(email.header.decode_header(value)))


def check_headers(p, rel, headers, info):
    names = ["From <sha>" if re.match(r"From [0-9a-f]{40} ", h) else h.split(":", 1)[0]
             for h in headers if not h.startswith((" ", "\t"))]
    if names != ["From", "Subject"]:
        p.add(rel, f"headers are {', '.join(names) or 'missing'}; expected only From: and Subject: "
                   "(delete From <sha>, Date: and MIME headers)")
    values, current = {}, None
    for h in headers:
        if h.startswith((" ", "\t")) and current:
            values[current] += " " + h.strip()
        elif ":" in h:
            current, v = h.split(":", 1)
            values[current] = v.strip()
    try:
        author = decode_header(values.get("From", ""))
        subject = decode_header(values.get("Subject", ""))
    except Exception as e:
        p.add(rel, f"cannot decode headers: {e}")
        return
    if not SUBJECT_RE.match(subject):
        p.add(rel, f"subject {subject!r} is not '[PATCH] <subsystem>: <summary>'")
    elif info["subject"] != subject[len("[PATCH] "):]:
        p.add(rel, f"git am would record the subject as {info['subject']!r}")
    if email.utils.parseaddr(author) != (info["author"], info["email"]):
        p.add(rel, f"git am would record the author as '{info['author']} <{info['email']}>', "
                   f"not {author!r} (in-body From:?)")
    m = ADDRESS_RE.match(info["email"])
    if not info["author"] or not m:
        p.add(rel, f"author {author!r} is not 'Name <address>'")
    else:
        domain = m.group("domain").lower()
        if (domain in PLACEHOLDER_DOMAINS or domain.endswith(tuple("." + d for d in PLACEHOLDER_DOMAINS))
                or "." not in domain or domain.rsplit(".", 1)[1] in PLACEHOLDER_TLDS):
            p.add(rel, f"author address {info['email']} is a placeholder")


def check_message(p, rel, message, info):
    for i, line in enumerate(message):
        if patchbreak(line):
            p.add(rel, f"git am would end the commit message at {line!r}")
            return
    if stripspace(info["message"]) != stripspace(message):
        p.add(rel, "git am would record a different commit message (in-body headers?)")
        return
    # The whole commit message: git never looks for trailers in its first paragraph.
    trailers = git(ROOT, "interpret-trailers", "--parse", "--no-divider",
                   input=info["subject"] + "\n\n" + "\n".join(info["message"]) + "\n").stdout.splitlines()
    for key, value_re in (("Origin", ORIGIN_RE), ("Upstream-Status", STATUS_RE)):
        found = [t.split(":", 1)[1].strip() for t in trailers if t.split(":", 1)[0] == key]
        anywhere = sum(1 for l in message if l.startswith(key + ":"))
        if len(found) != 1 or anywhere != 1:
            p.add(rel, f"needs exactly one {key}: line, in the trailer block git parses "
                       f"(found {anywhere}, {len(found)} as trailers)")
        elif not value_re.match(found[0]):
            p.add(rel, f"{key}: {found[0]!r} is not an allowed value")


def check_patch(p, rel, files_by_sub):
    data = (ROOT / rel).read_bytes()
    lines = data.split(b"\n")
    try:
        blank = lines.index(b"")
        sep = lines.index(b"---", blank)
    except ValueError:
        p.add(rel, "no header block and '---' separator found")
        return
    try:
        head = [l.decode("utf-8") for l in lines[:sep]]
    except UnicodeDecodeError as e:
        p.add(rel, f"headers or message are not valid UTF-8 ({e.reason})")
        return
    headers, message = head[:blank], head[blank + 1:]
    info = mailinfo(data)
    check_headers(p, rel, headers, info)
    check_message(p, rel, message, info)
    # Decoded author and subject too: RFC 2047 encoding hides CJK text in the raw header.
    for line in [info["author"], info["subject"]] + head:
        if CJK_RE.search(line):
            p.add(rel, f"headers or message contain CJK text: {line.strip()[:60]!r}")
            break
    files = set()
    git_headers = 0
    diff = lines[sep + 1:]
    for i, raw in enumerate(diff):
        if raw.startswith(b"+") and not raw.startswith(b"+++ "):
            try:
                added = raw.decode("utf-8")
            except UnicodeDecodeError:
                p.add(rel, f"added line is not valid UTF-8: {raw[1:61]!r}")
                continue
            if CJK_RE.search(added):
                p.add(rel, f"added line contains CJK text: {added[1:].strip()[:60]!r}")
            continue
        line = raw.decode("utf-8", "replace")
        if line == "GIT binary patch" or re.fullmatch(r"Binary files .* differ", line):
            p.add(rel, "contains a binary diff, which cannot be reviewed or checked")
        if line.startswith("diff --git "):
            git_headers += 1
            m = re.fullmatch(r"diff --git a/(\S+) b/(\S+)", line)
            if not m:
                p.add(rel, f"cannot parse {line!r}")
                continue
            files.update(m.groups())
        elif line.startswith("--- ") and i + 1 < len(diff) and diff[i + 1].startswith(b"+++ "):
            # File names of every hunk set, so a plain unified diff is checked too.
            for name in (line[4:], diff[i + 1][4:].decode("utf-8", "replace")):
                name = name.split("\t")[0]
                if name.startswith(("a/", "b/")):
                    files.add(name[2:])
    if not files:
        p.add(rel, "changes no files")
    elif not git_headers:
        p.add(rel, "diff is not in git format (no 'diff --git' lines); regenerate it with git format-patch")
    sub = Path(rel).parent.name
    for f in files:
        files_by_sub.setdefault(f, {}).setdefault(sub, []).append(rel)


def report_overlaps(p, files_by_sub, flavor=None):
    for f, subs in sorted(files_by_sub.items()):
        if len(subs) < 2:
            continue
        rels = [r for rs in subs.values() for r in rs]
        # A combination with a flavor reports only overlaps it adds to the common series.
        if flavor is not None and not any(r.startswith(f"flavors/{flavor}/") for r in rels):
            continue
        users = "; ".join(f"{s}: {', '.join(Path(r).name for r in rs)}" for s, rs in sorted(subs.items()))
        where = "" if flavor is None else f" with the {flavor} flavor"
        p.add(f, f"changed by more than one subsystem{where} ({users})")


def main():
    if len(sys.argv) > 1:
        sys.exit(__doc__.strip())
    p = Problems()
    check_base_conf(p)
    order = check_layout(p)
    common = {}
    for rel in order[None]:
        check_patch(p, rel, common)
    report_overlaps(p, common)
    for flavor, rels in order.items():
        if flavor is None:
            continue
        combined = {f: {s: list(rs) for s, rs in subs.items()} for f, subs in common.items()}
        for rel in rels:
            check_patch(p, rel, combined)
        report_overlaps(p, combined, flavor)
    if p.items:
        print("\n".join(p.items), file=sys.stderr)
        sys.exit(f"check: {len(p.items)} problem(s)")
    counts = ", ".join(f"{len(rels)} in {'series' if f is None else f'flavors/{f}/series'}" for f, rels in order.items())
    print(f"check: {sum(len(rels) for rels in order.values())} patches OK ({counts})")


if __name__ == "__main__":
    main()
