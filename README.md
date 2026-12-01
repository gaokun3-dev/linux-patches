# linux-patches

Mainline Linux kernel patch queue for the Huawei MateBook E Go 2022 / 2023 with the Snapdragon 8cx Gen 3 (`gaokun3`, `SC8280XP`, model `GK-W7X`). The 2022 standard edition uses the Snapdragon 8cx Gen 2 (`gaokun2`, `SC8180X`) and is not supported.

## Layout

| Path | Contents |
|---|---|
| `base.conf` | Upstream baseline: tag and commit from the kernel.org stable repository |
| `series` | All patches listed in application order |
| `patches/<subsystem>/NNNN-*.patch` | Patches numbered sequentially from `0001` per subsystem; subsystems modify disjoint sets of files |
| `config/` | Target-specific kernel configuration scripts (on this branch: `kernel-config-android.sh` and `kernel-config-7.4.sh`) |
| `scripts/replay.py` | Replays the patch queue onto a kernel tree |

Patches use mbox format (`From:`, `Subject: [PATCH]`, without `From <sha>` or `Date:` lines), with `Origin:` and `Upstream-Status:` trailers recording provenance and upstream status.

## Replay

```sh
scripts/replay.py <kernel-tree> [--branch <branch>] [--tag]
```

The kernel tree must be a clean git worktree that already contains the baseline commit specified in `base.conf`. The tool checks out the baseline and applies each patch in `series` sequentially via `git am`.

Replaying the same queue commit always produces identical commit hashes. The committer is always `github-actions[bot]`, so a replay on any machine produces the same commits; authors come from the patches. Each patch's author and committer dates are set to the timestamp of the last commit in this repository that modified that patch file, so editing one patch leaves all preceding commit hashes unchanged. Each replayed commit also ends with a `Patch:` trailer identifying its source file, and `--tag` creates a `q-<first-12-chars-of-queue-HEAD>` tag so builds and releases can pin it to reproduce the exact same source tree.

## License

This repository is licensed under GPL-2.0-only, the license of the Linux kernel; see [`LICENSE`](LICENSE). Kernel files added or changed by the patches keep the license in their `SPDX-License-Identifier` lines.
