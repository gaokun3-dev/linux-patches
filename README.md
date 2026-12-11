# linux-patches

Mainline Linux kernel patch queue for the Huawei MateBook E Go 2022 / 2023 with the Snapdragon 8cx Gen 3 (`gaokun3`, `SC8280XP`, model `GK-W7X` / `GK-W76`).

## Layout

| Path | Contents |
|---|---|
| `base.conf` | Pinned upstream kernel baseline (`BASE_TAG`, `BASE_COMMIT`, `BASE_URL`) |
| `series` | The common series: patches every target needs, in application order |
| `patches/<subsystem>/` | Patches numbered from `0001` per subsystem (disjoint file sets) |
| `flavors/<flavor>/` | Patches and config scripts that only one target needs: its own `series`, applied after the common series, `patches/<subsystem>/` and, if the flavor needs them, `config/` (on this branch: `android`, with `kernel-config-android.sh` and `kernel-config-7.4.sh`, and `desktop`, for desktop Linux distributions, which changes `gaokun3_defconfig` with a patch instead) |
| `scripts/` | Queue tooling (`replay.py`, `refresh.py`, `check.py`) |

## Replay

```sh
scripts/replay.py <kernel-tree> [--flavor <flavor>] [--fetch <url>]... [--fetch-base-url]
                  [--sparse] [--branch <branch>] [--tag <tag>]
```

Applies `series`, then with `--flavor` the flavor's series (for example `--flavor android`), onto the baseline in `base.conf` in a clean kernel git worktree (this repository must be a full clone). Replaying the same queue commit always produces identical commit hashes; `--tag` tags the result for reproducible builds. CI checks every pull request and replays it with each flavor, and publishes each `linux-*` branch, replayed with each flavor, to the generated kernel tree repository as `<branch>-gaokun-<flavor>` (for example `linux-7.4.y-gaokun-android` and `linux-7.4.y-gaokun-desktop`), with an immutable tag `<branch>-gaokun-<flavor>-<first 12 characters of the queue commit>` (see [`.github/workflows/replay.yml`](.github/workflows/replay.yml)).

`--fetch <url>` fetches the baseline into a tree that lacks it, initializing a missing or empty directory first (`--fetch-base-url` also tries `BASE_URL`). CI also passes `--sparse`, which fetches the baseline without file contents and checks out only the files the patches change; the commits are the same, but the tree cannot be built.

## Configuration

Start from `make ARCH=arm64 O=<kout> gaokun3_defconfig`. The desktop flavor changes `gaokun3_defconfig` itself, so a tree replayed with it, such as `linux-7.4.y-gaokun-desktop`, needs nothing more. For android, run the flavor's config scripts in order from the kernel source root:

```sh
bash <repo>/flavors/android/config/kernel-config-android.sh <kout>
bash <repo>/flavors/android/config/kernel-config-7.4.sh <kout>
```

Each script runs `olddefconfig` and verifies its required options.

## Changing patches

1. Replay the queue with the flavor whose patches you change (for common patches, any flavor): `scripts/replay.py <kernel-tree> --flavor android --branch work`
2. Amend commits in the kernel tree (keeping their `Patch:` trailers), then export diffs back with `scripts/refresh.py <kernel-tree> <patch>` (or `--all` after a baseline rebase; refresh.py takes the flavor from the `Patch:` trailers, or `--flavor`).
3. Run `scripts/check.py` before committing.

See [`AGENTS.md`](AGENTS.md) for patch format, subsystem rules, and baseline upgrade details.
