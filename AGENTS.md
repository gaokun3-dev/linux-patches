# AGENTS.md

This repository maintains mainline Linux kernel patch queues and configuration scripts for the **Huawei MateBook E Go (`gaokun3`, Snapdragon 8cx Gen 3 / `SC8280XP`)**.

## 1. Repository Layout & Boundaries

This patch queue is the single source of truth; the kernel tree is generated deterministically by [`scripts/replay.py`](scripts/replay.py) rather than edited directly:

- [`base.conf`](base.conf): Pinned upstream baseline (`BASE_TAG`, `BASE_COMMIT`, `BASE_URL` from the kernel.org stable tree).
- [`series`](series): Ordered list of all active patches applied onto the baseline by `scripts/replay.py`.
- `patches/<subsystem>/`: Kernel patches grouped by subsystem (`core`, `iommu`, `pcie-pm`, `wifi`, `ec-usb`, `drm`, `iris`, `camera`, `audio`, `input`, `dts`, `fingerprint`).
- `config/`: Target-specific kernel configuration scripts (on this branch: [`config/kernel-config-android.sh`](config/kernel-config-android.sh) and [`config/kernel-config-7.4.sh`](config/kernel-config-7.4.sh)) that adjust the base defconfig and assert required `CONFIG_*` values.
- `scripts/`: Queue tooling — [`scripts/replay.py`](scripts/replay.py) (replays `series` onto a clean kernel git worktree with deterministic commit hashes) and [`scripts/convert-7.4.py`](scripts/convert-7.4.py) (one-time migration script from `gaokun-android`).
- **Boundaries**: This repository holds kernel patches and kernel configuration scripts only. Downstream userspace layers, OS-specific packaging/HALs, and out-of-tree integrations (such as KernelSU / BakaSU) belong in their respective consumer repositories (e.g., `gaokun-android`).

## 2. Patch Queue Workflow & Format (`patches/` & `series`)

Kernel modifications are maintained as a declarative **patch queue** under `patches/` and applied onto the upstream baseline pinned in [`base.conf`](base.conf) via [`scripts/replay.py`](scripts/replay.py).

### Organization

- **Hierarchy by subsystem**: `patches/<subsystem>/` (`core`, `iommu`, `pcie-pm`, `wifi`, `ec-usb`, `drm`, `iris`, `camera`, `audio`, `input`, `dts`, `fingerprint`).
- **Local `0001..NNNN` numbering per subsystem directory**: Each subsystem directory numbers its patches independently from `0001` (`NNNN-<topic>.patch`). Do not use a global cross-directory number sequence.
- **Subsystem orthogonality**: Different `patches/<subsystem>/` directories must modify disjoint sets of kernel source files. Patches that touch the same file or depend on each other's context must live in the same subsystem directory in application order.
- **Keep [`series`](series) synchronized**: Every active patch under `patches/` must be listed in `series` in application order, and `series` must not reference missing files.

### What Belongs in `patches/` and What Does Not

- **Keep**: Active kernel patches applied to the baseline pinned in [`base.conf`](base.conf) and listed in [`series`](series).
- **Do NOT commit**:
  - **Retired, superseded, or already-upstreamed patches**: Delete them directly and remove them from `series` when upgrading baselines or replacing fixes (Git history preserves them; never create `archive/` or `old/` folders).
  - **Diagnostic or `printk`/trace probes**: Do not commit one-off debugging or tracing patches to `patches/`.
  - **Unlisted WIP snapshots, duplicate mailing-list copies, or out-of-tree downstream integrations**: Every patch in `patches/` must be listed in `series`; third-party downstream integrations (such as KernelSU) belong in their consumer repositories.

### Patch Format Guidelines

- **Generate with Git (`git format-patch -N`)**: Never hand-write diff headers or line counts. Always pass `-N` (`--no-numbered`) so `Subject:` uses `[PATCH]` rather than `[PATCH N/M]` series counters (avoiding cross-file churn when adding or removing patches).
- **Omit `From <sha>` and `Date:` lines**: Keep clean mbox headers starting with `From:` and `Subject:`. [`scripts/replay.py`](scripts/replay.py) derives deterministic author and committer dates from each patch file's last commit timestamp in this repository.
- **Standard English mbox header**:
  - `From: Name <email>`: Real author identity (never placeholders like `<local>` or `<dev@localhost>`).
  - `Subject: [PATCH] <subsystem>: <concise summary>` in English.
  - **Commit message body in English**: Explain the symptom, underlying mechanism or hardware/spec constraint, and why the change is made. Do not include chronological debugging diaries, session logs, or references to deleted/internal planning docs.
- **Provenance & upstream status trailers**: Immediately before the `---` separator (alongside any `Fixes:` / `Signed-off-by:` trailers), every patch must carry DEP-3 / Yocto trailers:
  - `Origin: local` | `Origin: backport, <commit / MR / URL>` | `Origin: other, <URL>`
  - `Upstream-Status: Pending` | `Upstream-Status: Backport [<ref>]` | `Upstream-Status: Inappropriate [<reason>]` (e.g., `[firmware workaround]`, `[device-specific policy]`, `[downstream-specific]`)

## 3. Development Workflow & Verification

- **Verify symbols from kernel source**: Always `grep` the target kernel source tree (at `BASE_COMMIT` or replayed `HEAD`) for exact `CONFIG_*` names, Kconfig dependencies, driver APIs, DT bindings, and file paths; never guess from memory.
- **Built-in vs. modular config (`=y` vs. `=m`)**: Follow the target branch's kernel module policy. On module-less targets (such as [`config/kernel-config-android.sh`](config/kernel-config-android.sh)), required drivers and their Kconfig suppliers must be built in (`=y`), enabled explicitly, and asserted after `olddefconfig`.
- **Respect driver & subsystem boundaries**: Place fixes in the driver or subsystem where the problem originates rather than layering workarounds elsewhere. Keep scripts and configs host-agnostic (never hardcode personal file paths, hostnames, network addresses, or credentials).
- **Commit queue changes before replaying**: [`scripts/replay.py`](scripts/replay.py) refuses uncommitted changes in `series`, `base.conf`, or `patches/` because patch commit timestamps are replay inputs.
- **Hardware safety**: Writing `boot` partitions, altering ESP boot entries, writing EC charging thresholds, or issuing untested TrustZone SMCs requires explicit user confirmation beforehand.
- **Local verification commands**:
  - Replay patch queue: `python3 scripts/replay.py <kernel-tree> [--branch <branch>] [--tag]`
  - Apply and verify the branch's kernel config scripts under `config/` (run from the kernel source tree root; on this branch: `bash <repo>/config/kernel-config-android.sh <kout>` and `bash <repo>/config/kernel-config-7.4.sh <kout>`)

## 4. Language & Documentation Conventions

### Language

- **English only across this repository**: Write all repository commit messages, documentation ([`README.md`](README.md), [`AGENTS.md`](AGENTS.md)), script comments and CLI output (`scripts/`, `config/`), patch headers and descriptions (`patches/**/*.patch`), and kernel runtime log messages (`dmesg`) in English.
- Pre-split commits imported from `gaokun-android` are kept in their original language as historical archive; all commits and edits from the split onward must be in English.

### Content & Style

- Document **current architecture, design rationale (why), replay/config verification steps, and known limitations**. Comments in scripts and config files should explain non-obvious hardware, Kconfig, or kernel constraints rather than change history.
- **No raw work logs in the repo**: Do not commit debugging diaries, chronological trial-and-error logs, stage plans (`*-plan.md`), or raw experiment dumps (historical context belongs in commit messages and PR descriptions).
- **No ad-hoc internal IDs**: Do not invent custom tracking codes in docs, comments, or commit messages; reference upstream commits, mailing-list URLs, or GitHub Issue/PR numbers instead.
