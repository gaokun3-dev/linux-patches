#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Kernel config changes required for the 7.4 migration. Run after
# flavors/android/config/kernel-config-android.sh (to be folded into it when merged).
# Like kernel-config-android.sh, run from the kernel source tree root:
#   bash <path>/kernel-config-7.4.sh <kernel-out-dir>
set -euo pipefail
OUT="${1:?Usage: $0 <kernel-out-dir>}"

# ---- binder ----
# v7.4 removed the C binder implementation (fd2bc059ed "binder: rm -f binder.c"),
# leaving only the Rust driver. The old ANDROID_BINDER_IPC and ANDROID_BINDERFS
# symbols are dropped by olddefconfig; binderfs is included in ANDROID_BINDER_IPC_RUST.
# Without binder, servicemanager and vold abort on boot and init reboots with vold-failed.
# If rustc, bindgen, or rust-src is missing from PATH, or another CONFIG_RUST
# dependency is unsatisfied, olddefconfig silently disables it; assert below and
# report likely causes.
./scripts/config --file "$OUT/.config" --enable RUST --enable ANDROID_BINDER_IPC_RUST \
    --set-str ANDROID_BINDER_DEVICES "binder,hwbinder,vndbinder"

# ---- SCHEDSTATS: task_struct layout in Rust bindings ----
# `struct sched_statistics stats` inside task_struct is 64-byte aligned. When
# SCHEDSTATS is disabled it becomes an empty struct, and bindgen (observed with
# 0.73.2) drops that alignment in the generated Rust type, shifting every field
# after stats (mm, cred, pid, tgid, comm, fs, ...) forward by 48 bytes when
# UCLAMP_TASK is enabled. Because the kernel invokes bindgen with --no-layout-tests,
# the build succeeds, Rust binder reads the wrong mm pointer, mmap returns EINVAL,
# and servicemanager fails to start. Enabling SCHEDSTATS keeps the struct non-empty
# so alignment matches. Statistics collection is controlled at runtime (off by
# default), with negligible overhead.
./scripts/config --file "$OUT/.config" --enable SCHEDSTATS

CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
make ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" O="$OUT" olddefconfig >/dev/null

bad=0
for s in RUST ANDROID_BINDER_IPC_RUST SCHEDSTATS; do
    grep -qx "CONFIG_$s=y" "$OUT/.config" || { echo "  ✗ CONFIG_$s is not =y" >&2; bad=1; }
done
grep -qx 'CONFIG_ANDROID_BINDER_DEVICES="binder,hwbinder,vndbinder"' "$OUT/.config" ||
    { echo "  ✗ CONFIG_ANDROID_BINDER_DEVICES does not match expected value" >&2; bad=1; }
if ! grep -qx 'CONFIG_RUST=y' "$OUT/.config"; then
    # Beyond toolchain availability (RUST_IS_AVAILABLE), CONFIG_RUST has extra
    # Kconfig dependencies (see config RUST in init/Kconfig); make rustavailable
    # checks only the former.
    if ! grep -qx 'CONFIG_RUST_IS_AVAILABLE=y' "$OUT/.config"; then
        echo "  CONFIG_RUST was disabled: Rust toolchain unavailable; run 'make rustavailable' to check why." >&2
    elif grep -qx 'CONFIG_DEBUG_INFO_BTF=y' "$OUT/.config" &&
         ! grep -qx 'CONFIG_PAHOLE_HAS_LANG_EXCLUDE=y' "$OUT/.config"; then
        echo "  CONFIG_RUST was disabled: DEBUG_INFO_BTF is enabled, which requires pahole >= 1.24." >&2
    else
        echo "  CONFIG_RUST was disabled: toolchain is available; check remaining depends on for config RUST in init/Kconfig." >&2
    fi
fi
if [ $bad -ne 0 ]; then
    echo "Assertion failed: one or more symbols above did not match expected values." >&2
    exit 1
fi
echo "== 7.4 config assertions passed: RUST, ANDROID_BINDER_IPC_RUST, SCHEDSTATS =y =="
