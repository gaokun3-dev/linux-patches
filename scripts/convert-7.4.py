#!/usr/bin/env python3
"""Convert the gaokun-android 7.2.9 patch queue and 7.4 staging area into
this repository's 7.4 layout.

Inputs (carried over from gaokun-android in this repository):
  patches/kernel/<subsystem>/NNNN-*.patch  dev patch queue (7.2.9)
  patches/migration-7.4/                   7.4 staging area: base/, drop.tsv, override/, add/
  scripts/kernel-apply-patches.sh, scripts/kernel-config-android.sh

Outputs:
  patches/<subsystem>/NNNN-<slug>.patch    buildbot layer sorted into subsystems,
                                           numbered sequentially from 0001 per subsystem
  series                                   full patch list in application order
  base.conf                                upstream baseline metadata
  config/                                  kernel configuration scripts

KernelSU is not kept in this repository: BakaSU and its patches remain in
gaokun-android and are integrated by the build flow.

Because subsystems touch disjoint sets of files, moving the buildbot layer
from the head of the chain to the start of each subsystem does not change the
final tree, verified byte-for-byte by comparing scripts/replay.py output
against the chain rebuilt by migrate.py. Uses only the Python standard library.
"""
import importlib.util
import re
import shutil
import subprocess
import sys
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MIG = ROOT / "patches" / "migration-7.4"

# Buildbot patches whose files were not modified on dev, assigned by topic
BASE_SUBSYSTEM = {
    "drm-msm-dsi-avoid-link-clock-toggles-during-active-v": "drm",
    "HACK-pinctrl-qcom-sc8280xp-do-not-map-touchscreen-s-": "input",
    "Bluetooth-btqca-only-set-USE_BDADDR_PROPERTY-when-ad": "wifi",
    "drm-msm-dpu-fix-DSC-timing-width-truncation": "drm",
}


def die(msg):
    sys.exit(f"convert-7.4: error: {msg}")


def git(*args):
    r = subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True)
    if r.returncode:
        die(f"git {' '.join(args)} failed: {r.stderr.strip()}")
    return r.stdout


def sanitize(subject):
    """Match git format-patch filename sanitization rules."""
    s = re.sub(r"^\[PATCH[^\]]*\]\s*", "", subject)
    s = re.sub(r"[^A-Za-z0-9._]+", "-", s)
    s = re.sub(r"\.+", ".", s)
    return s.strip("-.")


def files_of(path):
    return set(re.findall(r"^diff --git a/(\S+) b/", path.read_text(errors="replace"), re.M))


def main():
    if git("status", "--porcelain"):
        die("working tree has uncommitted changes")
    sys.dont_write_bytecode = True  # Avoid leaving __pycache__ under patches/migration-7.4/
    spec = importlib.util.spec_from_file_location("migrate", MIG / "migrate.py")
    mig = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mig)
    series, info = mig.build_series()
    if info.get("stale") or info.get("dangling"):
        die(f"staging area is out of sync with dev: {info}")

    # Subsystem assignment: dev/override by key, add by directory, base by modified files
    owner = defaultdict(set)
    for it in series:
        if it["source"] != "base":
            sub = it["key"].split("/")[1] if it["source"] == "add" else it["key"].split("/")[0]
            it["sub"] = sub
            for f in files_of(it["path"]):
                owner[f].add(sub)
    clash = {f: s for f, s in owner.items() if len(s) > 1}
    if clash:
        die(f"files modified by multiple subsystems: {sorted(clash.items())[:5]}")
    for it in series:
        if it["source"] != "base":
            continue
        subs = Counter(s for f in files_of(it["path"]) for s in owner.get(f, ()))
        slug = it["key"].split("/", 1)[1]
        if len(subs) == 1:
            it["sub"] = next(iter(subs))
        elif not subs and slug in BASE_SUBSYSTEM:
            it["sub"] = BASE_SUBSYSTEM[slug]
        else:
            die(f"cannot determine subsystem for {it['key']}: {dict(subs)}")
        for f in files_of(it["path"]):
            owner[f].add(it["sub"])
    clash = {f: s for f, s in owner.items() if len(s) > 1}
    if clash:
        die(f"files modified by multiple subsystems after placing buildbot patches: {sorted(clash.items())[:5]}")

    # Order subsystems by first non-base patch; within each subsystem, buildbot patches go first while keeping chain order
    order = []
    for it in series:
        if it["source"] != "base" and it["sub"] not in order:
            order.append(it["sub"])
    if any(it["sub"] not in order for it in series):
        die("found subsystem containing only buildbot patches")
    groups = {s: [it for it in series if it["sub"] == s and it["source"] == "base"]
              + [it for it in series if it["sub"] == s and it["source"] != "base"] for s in order}

    out = ROOT / "patches.new"
    if out.exists():
        die(f"{out} already exists")
    lines = []
    for sub in order:
        (out / sub).mkdir(parents=True)
        for n, it in enumerate(groups[sub], 1):
            slug = sanitize(it["subject"]) if it["source"] == "base" else mig.slug_of(it["path"])
            name = f"{n:04d}-{slug}.patch"
            shutil.copyfile(it["path"], out / sub / name)
            lines.append(f"patches/{sub}/{name}")
    if len(lines) != len(series):
        die("patch count mismatch")

    conf = mig.read_conf()
    old = {p: ROOT / p for p in ("patches/kernel", "patches/migration-7.4")}
    git("rm", "-r", "-q", "patches/kernel", "scripts/kernel-apply-patches.sh")
    (ROOT / "config").mkdir()
    git("mv", "scripts/kernel-config-android.sh", "config/kernel-config-android.sh")
    git("mv", "patches/migration-7.4/kernel-config-7.4.sh", "config/kernel-config-7.4.sh")
    git("rm", "-r", "-q", "patches/migration-7.4")
    for p in old.values():
        if p.exists():
            shutil.rmtree(p)
    out.rename(ROOT / "patches")
    (ROOT / "series").write_text("\n".join(lines) + "\n")
    (ROOT / "base.conf").write_text(
        "# Upstream baseline (tag from kernel.org stable tree)\n"
        f"BASE_TAG={conf['BASE_TAG']}\nBASE_COMMIT={conf['BASE_COMMIT']}\nBASE_URL={conf['BASE_URL']}\n")
    git("add", "-A", "patches", "series", "base.conf", "config")
    print(f"Conversion complete: {len(lines)} patches across {len(order)} subsystems")
    for sub in order:
        nb = sum(1 for it in groups[sub] if it["source"] == "base")
        print(f"  {sub:<12}{len(groups[sub]):>4} (buildbot layer: {nb})")


if __name__ == "__main__":
    main()
