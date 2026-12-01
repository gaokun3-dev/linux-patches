# AGENTS.md

This repository maintains mainline Linux kernel patch queues and configuration scripts for the **Huawei MateBook E Go (`gaokun3`, Snapdragon 8cx Gen 3 / `SC8280XP`)**.

## 1. Repository Layout & Boundaries

This patch queue is the single source of truth; the kernel tree is generated deterministically by [`scripts/replay.py`](scripts/replay.py) rather than edited directly:

- [`base.conf`](base.conf): Pinned upstream baseline (`BASE_TAG`, `BASE_COMMIT`, `BASE_URL` from the kernel.org stable tree).
- [`series`](series): Ordered list of all active patches.
- `patches/<subsystem>/`: Kernel patches grouped by subsystem.
- `config/`: Target-specific kernel configuration scripts that adjust the base defconfig and assert required `CONFIG_*` values.
- [`scripts/replay.py`](scripts/replay.py): Replays `series` onto a clean kernel git worktree with deterministic commit hashes.
- [`scripts/refresh.py`](scripts/refresh.py): Exports patches again from the commits of a replayed kernel tree.
- [`scripts/check.py`](scripts/check.py): Checks the queue against the rules below; CI runs it and a replay on every pull request.
- **Boundaries**: This repository holds kernel patches and kernel configuration scripts only. Downstream userspace layers, OS-specific packaging/HALs, and out-of-tree integrations (such as KernelSU / BakaSU) belong in their respective consumer repositories (e.g., `gaokun-android`).

## 2. Patch Queue Workflow & Format (`patches/` & `series`)

### Organization

- **Local `0001..NNNN` numbering per subsystem directory**: Each subsystem directory numbers its patches independently from `0001` (`NNNN-<topic>.patch`). Do not use a global cross-directory number sequence.
- **Subsystem orthogonality**: Different `patches/<subsystem>/` directories must modify disjoint sets of kernel source files. Patches that touch the same file or depend on each other's context must live in the same subsystem directory in application order.
- **Keep [`series`](series) synchronized**: Every file under `patches/` must be listed in `series` in application order, and `series` must not reference missing files.
- **Delete retired patches**: Remove retired, superseded, or already-upstreamed patches from `patches/` and `series`; Git history preserves them, so never create `archive/` or `old/` folders.
- **No diagnostic patches**: Do not commit one-off debugging, `printk`, or tracing probes.

### Patch Format Guidelines

- **Create patches with Git**: Make a new patch with `git format-patch -N` (`--no-numbered` keeps `Subject:` at `[PATCH]` rather than `[PATCH N/M]`), then delete the `From <sha>` line and the `Date:` header so it starts with `From:` and `Subject:`. For non-ASCII text, `git format-patch` also adds `MIME-Version`, `Content-Type` and `Content-Transfer-Encoding`: delete those too, the file stays UTF-8. `scripts/check.py` runs `git mailinfo` on every patch and reports any difference between what `git am` would record and the headers and message as written.
- **Never hand-edit diffs**: To change a patch, replay the queue, amend its commit in the kernel tree (keeping its `Patch:` trailer), and run `scripts/refresh.py <tree> <patch>`. Every patch must apply cleanly on top of the previous ones; replay does not fall back to a three-way merge. To move to a new baseline, apply `series` with `git am -3`, resolve conflicts, then run `scripts/refresh.py <tree> --all`.
- **Standard English mbox header**:
  - `From: Name <email>`: Real author identity (never placeholders like `<local>` or `<dev@localhost>`).
  - `Subject: [PATCH] <subsystem>: <concise summary>` in English.
  - **Commit message body**: Explain the symptom, underlying mechanism or hardware/spec constraint, and why the change is made. No debugging diaries, session logs, or references to deleted/internal planning docs.
- **Provenance & upstream status trailers**: Immediately before the `---` separator (alongside any `Fixes:` / `Signed-off-by:` trailers), every patch must carry DEP-3 / Yocto trailers:
  - `Origin: local` | `Origin: backport, <commit / MR / URL>` | `Origin: other, <URL>`
  - `Upstream-Status: Pending` | `Upstream-Status: Submitted [<URL>]` | `Upstream-Status: Backport [<ref>]` | `Upstream-Status: Inappropriate [<reason>]` (e.g., `[firmware workaround]`, `[device-specific policy]`, `[downstream-specific]`)

## 3. Development Workflow & Verification

- **Verify against the kernel source**: `grep` the tree at `BASE_COMMIT` or the replayed `HEAD` for `CONFIG_*` names, Kconfig dependencies, driver APIs, DT bindings, and file paths instead of relying on memory.
- **Built-in vs. modular config (`=y` vs. `=m`)**: Follow the target branch's kernel module policy. On module-less targets (such as [`config/kernel-config-android.sh`](config/kernel-config-android.sh)), required drivers and their Kconfig suppliers must be built in (`=y`), enabled explicitly, and asserted after `olddefconfig`.
- **Fix problems where they originate**: Place fixes in the driver or subsystem where the problem originates rather than layering workarounds elsewhere. Keep scripts and configs host-agnostic (no personal file paths, hostnames, network addresses, or credentials).
- **Hardware safety**: Writing `boot` partitions, altering ESP boot entries, writing EC charging thresholds, or issuing untested TrustZone SMCs requires explicit user confirmation beforehand.
- **Config scripts**: Run them from the kernel source tree root, in order (on this branch: `bash <repo>/config/kernel-config-android.sh <kout>`, then `bash <repo>/config/kernel-config-7.4.sh <kout>`).

## 4. Language & Documentation Conventions

- **English only**: Everything in this repository is written in English, including commit messages, documentation, script comments and output, patches, and kernel log messages. Pre-split commits imported from `gaokun-android` keep their original language.
- **Comments explain constraints**: Comments in scripts and config files explain non-obvious hardware, Kconfig, or kernel constraints rather than change history.
- **No raw work logs**: Do not commit debugging diaries, trial-and-error logs, stage plans (`*-plan.md`), or raw experiment dumps; historical context belongs in commit messages and PR descriptions.
- **No ad-hoc internal IDs**: Do not invent custom tracking codes in docs, comments, or commit messages; reference upstream commits, mailing-list URLs, or GitHub Issue/PR numbers instead.
