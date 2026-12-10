#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Adjust gaokun3_defconfig for desktop Linux distributions.
# Run from the kernel source tree root:
#   bash <path>/kernel-config-desktop.sh <kernel-out-dir>
set -euo pipefail
OUT="${1:?Usage: $0 <kernel-out-dir>}"

# ---- BORE (sched/0001) ----
# SCHED_BORE defaults to y; enable it explicitly so that the check below
# catches a baseline where the option has gone. kernel.sched_bore=0 turns
# the burst scoring off at run time.
./scripts/config --file "$OUT/.config" --enable SCHED_BORE

# ---- BBRv3 (net/0001, net/0002) ----
# Every congestion control but CUBIC sits behind TCP_CONG_ADVANCED. BBRv3 is
# the module tcp_bbr3, registered as "bbr3"; CUBIC stays the default, and
# net.ipv4.tcp_congestion_control=bbr3 selects BBRv3.
./scripts/config --file "$OUT/.config" --enable TCP_CONG_ADVANCED --module TCP_CONG_BBR3

CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
make ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" O="$OUT" olddefconfig >/dev/null

bad=0
grep -qx 'CONFIG_SCHED_BORE=y' "$OUT/.config" || { echo "  ✗ CONFIG_SCHED_BORE is not =y" >&2; bad=1; }
grep -qx 'CONFIG_TCP_CONG_BBR3=m' "$OUT/.config" || { echo "  ✗ CONFIG_TCP_CONG_BBR3 is not =m" >&2; bad=1; }
exit "$bad"
