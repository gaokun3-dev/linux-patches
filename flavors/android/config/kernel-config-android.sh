#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Adjust the buildbot gaokun3_defconfig so it can run Android.
# Run from the kernel source tree root:
#   bash <path>/kernel-config-android.sh <kernel-out-dir>
#
# Every option here has been verified as required (see docs/dev/android-bringup.md in gaokun-android).
set -u
OUT="${1:?Usage: $0 <kernel-out-dir>}"

./scripts/config --file "$OUT/.config" \
    `# -- Dynamic partitions: first-stage init uses DM in the ramdisk where no modules exist --` \
    --enable BLK_DEV_DM --enable DM_VERITY --enable DM_BUFIO --enable DM_SNAPSHOT \
    \
    `# -- SELinux: hard requirement for Android --` \
    --enable SECURITY --enable SECURITY_NETWORK --enable AUDIT \
    --enable SECURITY_SELINUX --enable SECURITY_SELINUX_BOOTPARAM \
    --enable SECURITY_SELINUX_DEVELOP --enable SECURITY_SELINUX_AVC_STATS \
    \
    `# -- Crash logging: no serial console on this device, so crash logs go through EFI variables --` \
    `# 2026-10-30: default disabled (EFI_VARS_PSTORE_DEFAULT_DISABLE). Uncleaned dump-type* variables` \
    `#    fill NVRAM, preventing firmware from creating new boot entries or booting USB media` \
    `#    (see efi_pstore.pstore_disable=1 comment in BoardConfig.mk).` \
    `#    To capture crashes during dev: pass efi_pstore.pstore_disable=0 on cmdline, then clear with scripts/pstore-ctl.sh clear.` \
    --enable PSTORE --enable PSTORE_RAM --enable PSTORE_CONSOLE --enable PSTORE_PMSG \
    --disable PSTORE_COMPRESS --enable EFI_VARS_PSTORE --enable EFI_VARS_PSTORE_DEFAULT_DISABLE \
    --enable MAGIC_SYSRQ --enable DEBUG_FS \
    \
    `# -- adb / USB gadget --` \
    `# WARNING: USB_CONFIGFS_F_FS etc. are bool sub-options under tristate parents;` \
    `#    when the parent is =m they still display =y while the whole stack lives in modules.` \
    `#    Android loads no modules, so mounting functionfs fails with ENODEV (unknown fs type is also ENODEV).` \
    `#    All three parent symbols must be explicitly =y (see docs/dev/android-bringup.md).` \
    --enable CONFIGFS_FS --enable USB_LIBCOMPOSITE --enable USB_CONFIGFS --enable USB_F_FS \
    --enable USB_CONFIGFS_F_FS --enable USB_CONFIGFS_ACM \
    --enable USB_CONFIGFS_MASS_STORAGE --enable USB_CONFIGFS_ECM \
    --enable USB_CONFIGFS_RNDIS --enable USB_CONFIGFS_EEM \
    `# USB MIDI preference: gadget MIDI function (functions/midi.gs5, init.gaokun3.usb.rc), requires SND_RAWMIDI.` \
    --enable USB_CONFIGFS_F_MIDI \
    --enable OVERLAY_FS

# ---- Allow the same kernel image to boot the LiveCD installer (see installer/tools/README.md in gaokun3-dev/installer) ----
# LiveCD and Android share a single kernel binary, changing only initramfs and cmdline.
# These options are inert on Android (zero overhead when unused) but required for LiveCD boot/install:
#   SQUASHFS   -- LiveCD rootfs is squashfs; defaults to =m, and the LiveCD initramfs has no modules
#                 (same "=m pitfall" hit 13 times in this project)
#   NTFS3_FS   -- read-only mount of Windows partition before install to check hibernation state
#   NLS_UTF8   -- non-ASCII filenames on FAT filesystems
#   ISO9660_FS -- LiveCD ships as a hybrid ISO: when dd-written to USB, squashfs lives inside ISO9660
#                 and initramfs must mount it (Rock Ridge long names are always supported in kernel)
# WARNING: NTFS3_FS has `depends on !NTFS_FS || m` -- as long as the legacy NTFS_FS compatibility
#    alias (left after mainline dropped fs/ntfs) remains enabled, ntfs3 is forced to =m and
#    olddefconfig reverts `--enable` back to m, failing the assertion as "CONFIG_NTFS3_FS=m".
./scripts/config --file "$OUT/.config" --disable NTFS_FS
./scripts/config --file "$OUT/.config"     --enable SQUASHFS --enable SQUASHFS_ZSTD --enable SQUASHFS_XZ     --enable NTFS3_FS --enable NLS_UTF8 --enable ISO9660_FS

# Android's suspend framework relies on /sys/power/wake_lock (CONFIG_PM_WAKELOCKS).
# Without it, SystemSuspend falls back to wakeup_count mode; during bring-up when s2idle
# resume was broken (EC suspend issue from Stage 3), idling 45-60 s triggered:
#     I PM : suspend entry (s2idle)
# cutting off adb/network with no wakeup until power-cycle.
# On 2026-08-19 while debugging crDroid, this shrank every test window to 45 s and was
# initially misdiagnosed as a system_server crash reboot.
# With wake_lock available, init can unconditionally hold a lock in early-init to block
# autosleep (see device/huawei/gaokun3/init.gaokun3.rc), regardless of AC power.
#
# cgroup v1: split out and disabled by default since 6.12+. Android's cgroups.json requires
# cpuset on v1; without it SetupCgroups fails -> bootstrap-apexd-failed reboot
# (see docs/dev/android-bringup.md).
#
# 2026-08-20 silent failure fix: these 5 options were originally inside line continuations
# of the ./scripts/config call above, right after plain # comment lines. In bash, a # comment
# terminates backslash line continuation, ending the command early so none of these 5 flags
# took effect (only leaving "--enable: command not found" on stderr). Existing devices only
# kept working because their old .config still had them; a clean build from buildbot defconfig
# reproduced the cgroup v1 boot failure. Keep this as a standalone command and assert these
# symbols in MUST_Y below so any breakage fails loudly.
./scripts/config --file "$OUT/.config" \
    --enable PM_WAKELOCKS \
    --enable CPUSETS_V1 --enable MEMCG_V1 \
    --enable UCLAMP_TASK --enable UCLAMP_TASK_GROUP

./scripts/config --file "$OUT/.config" \
    \
    `# -- buildbot defconfig targets Ubuntu: these critical drivers are =m,` \
    `#    whereas Android has no module loader, so they must be =y.` \
    `#    Observed failures (see docs/dev/android-bringup.md): all three dwc3 controllers` \
    `#    failed with "failed to initialize core" (missing femto USB2 PHY + refgen supply),` \
    `#    a9c000.i2c never probed -> EC dead, cpufreq found no icc path.` \
    `#    Symbol names verified from Makefiles (module name != config symbol):` \
    `#      i2c_qcom_geni          -> I2C_QCOM_GENI` \
    `#      phy_qcom_snps_femto_v2 -> PHY_QCOM_USB_SNPS_FEMTO_V2` \
    `#      nvmem_qcom-spmi-sdam   -> NVMEM_SPMI_SDAM` \
    `#      spi_geni_qcom          -> SPI_QCOM_GENI` \
    --enable I2C_QCOM_GENI --enable PHY_QCOM_USB_SNPS_FEMTO_V2 \
    --enable REGULATOR_QCOM_REFGEN --enable INTERCONNECT_QCOM_OSM_L3 \
    --enable NVMEM_SPMI_SDAM --enable SPI_QCOM_GENI \
    --enable POWER_SEQUENCING_QCOM_WCN \
    \
    `# -- Forward-looking networking/BPF options (from mainline-generic gaokun3 fragment,` \
    `#    see docs/dev/android-bringup.md), required once netd/bpfloader/lmkd come up.` \
    `#    The legacy iptables tables depend on IP_NF_IPTABLES_LEGACY / IP6_NF_IPTABLES_LEGACY` \
    `#    (=m in gaokun3_defconfig), which would cap every table, match and target here and in` \
    `#    the networking section below at =m. BPF_EVENTS and the KPROBE_EVENTS it needs sit` \
    `#    inside the FTRACE menu (off in gaokun3_defconfig); BPF_LSM depends on BPF_EVENTS.` \
    --enable NETFILTER_XTABLES --enable IP_NF_IPTABLES --enable IP_NF_IPTABLES_LEGACY \
    --enable IP_NF_FILTER --enable IP_NF_TARGET_REJECT \
    --enable IP6_NF_IPTABLES --enable IP6_NF_IPTABLES_LEGACY --enable IP6_NF_FILTER \
    --enable IP6_NF_TARGET_REJECT --enable NETFILTER_XT_MATCH_BPF \
    --enable NETFILTER_XT_MATCH_OWNER --enable NETFILTER_XT_MATCH_MARK \
    --enable NETFILTER_XT_TARGET_IDLETIMER --enable NETFILTER_XT_TARGET_MARK \
    --enable FTRACE --enable KPROBES --enable BPF_EVENTS --enable BPF_LSM --enable BPF_JIT_ALWAYS_ON \
    \
    `# -- Framework / memory management (same source) --` \
    --enable ZRAM --enable ZRAM_BACKEND_LZ4 --enable ZRAM_BACKEND_ZSTD \
    --enable ZRAM_WRITEBACK --enable ZRAM_MULTI_COMP \
    --enable INPUT_UINPUT --enable CFS_BANDWIDTH --enable TASK_DELAY_ACCT \
    --enable DM_UEVENT --enable DM_VERITY_FEC --enable DM_CRYPT \
    --enable FS_ENCRYPTION --enable FS_VERITY \
    --enable EROFS_FS --enable EROFS_FS_XATTR --enable EROFS_FS_POSIX_ACL \
    --enable F2FS_FS --enable F2FS_FS_XATTR --enable F2FS_FS_POSIX_ACL \
    --enable F2FS_FS_SECURITY
# WARNING: Do not copy DM_DEFAULT_KEY (android-common only, absent in mainline).

# --- Stage 4: Wi-Fi + BT full stack =y (Android loads no modules; 11th "=m pitfall") ---
#   PCI_PWRCTRL_PWRSEQ is a non-prompt symbol selected by ATH11K_PCI (via HAVE_PWRCTRL);
#   when =m, nothing powers up WCN6855 -> PCI domain 0006 never enumerates.
#   WARNING: olddefconfig must pass ARCH=arm64, or x86 Kconfig resolution strips arm64 symbols.
./scripts/config --file "$OUT/.config" \
    --enable CFG80211 --enable MAC80211 --enable RFKILL \
    --enable ATH_COMMON --enable ATH11K --enable ATH11K_PCI \
    --enable QRTR --enable QRTR_MHI --enable QRTR_SMD --enable QRTR_TUN \
    --enable MHI_BUS --enable MHI_BUS_PCI_GENERIC \
    --enable QCOM_QMI_HELPERS --enable PCI_PWRCTRL_PWRSEQ \
    --enable BT --enable BT_BREDR --enable BT_LE \
    --enable BT_QCA --enable BT_HCIUART \
    --enable USB_STORAGE --enable USB_UAS
# BT_HCIUART_QCA defaults to y under BT_HCIUART.
# USB_STORAGE/UAS: lets Android access a USB drive's Ubuntu ESP for boot/DTB maintenance without rebooting.

# --- Wi-Fi country code: forward Android regulatory hints to WCN6855 firmware ---
#   ath11k is REGULATORY_WIPHY_SELF_MANAGED; allowed channels come from firmware based on country code.
#   When wpa_supplicant sets a country code (NL80211_CMD_REQ_SET_REG), cfg80211 forwards it to
#   ath11k_reg_notifier, which returns early unless ATH_REG_DYNAMIC_USER_REG_HINTS is enabled
#   (drivers/net/wireless/ath/ath11k/reg.c), leaving firmware to rely solely on 802.11d AP beacons.
#   Enabling this lets the framework's country code (inferred from scan results via Gaokun3WifiOverlay
#   when no cellular modem is present) reach firmware; the framework side also requires the private
#   wpa_supplicant driver cmd library (device/huawei/gaokun3/wifi/wpa_supplicant_8_lib).
#   ATH_REG_DYNAMIC_USER_REG_HINTS depends on CFG80211_CERTIFICATION_ONUS (which depends on EXPERT;
#   see DPM_WATCHDOG below). ONUS only unlocks extra options while keeping defaults such as
#   CFG80211_REQUIRE_SIGNED_REGDB=y unchanged.
./scripts/config --file "$OUT/.config" \
    --enable CFG80211_CERTIFICATION_ONUS \
    --enable ATH_REG_DYNAMIC_USER_REG_HINTS

# Critical and easily missed:
#   CONFIG_SECURITY_SELINUX=y only compiles SELinux into the kernel; it does not activate it.
#   Active LSMs are controlled by CONFIG_LSM. buildbot defaults to apparmor without selinux, so
#   selinuxfs never registers and Android init silently exits during selinux_setup.
#   SELinux and AppArmor are both major LSMs and cannot be active simultaneously here, so remove apparmor.
./scripts/config --file "$OUT/.config" \
    --set-str LSM "landlock,lockdown,yama,integrity,selinux,bpf"

# --- Stage 5: Audio chain + Bluetooth profiles + thermal (12th "=m pitfall") ---
#   Why the sound card failed to register: LPASS pinctrl was =m.
#     rx/tx/wsa macros reference *-swr-default-state under /soc@0/pinctrl@33c0000 in pinctrl-0,
#     so fw_devlink treats 33c0000.pinctrl as a supplier; as a module it never loads -> macros stay
#     deferred -> SoundWire waits on macros -> sound node waits on DAIs -> /proc/asound/cards shows
#     "no soundcards". Observed dmesg:
#       platform 3200000.rxmacro: deferred probe pending:
#         platform: wait for supplier /soc@0/pinctrl@33c0000/rx-swr-default-state
#   SC_LPASSCC_8280XP: LPASS clock controller supplying mclk/npl to macros.
#   SND_SOC_WSA883X: built-in wsa8830 speakers (DT compatible sdw10217020200 = mfg 0x0217 part 0x0202,
#     same as ThinkPad X13s), previously not compiled at all.
#   QRTR_SMD: rpmsg transport for QRTR used by pd-mapper to talk to ADSP (previously stayed =m even
#     with --enable, so asserted in MUST_Y below).
#   BT: hci0 already works (BT_QCA + HCIUART_QCA are y), but RFCOMM/HIDP/UHID were =m -> BT HID/SPP broken.
#   Thermal/BW: QCOM_SPMI_ADC5 etc. were =m -> PMIC thermal sensors missing; ICC_BWMON scales memory BW.
#   QCOM_SPMI_ADC_TM5: PMIC thermistor threshold monitor backing DT thermal zones sys_therm1-4 and 7.
#     With no module loading, =m drops those zones, leaving only the 85 C SoC die trip point.
#   gaokun3_defconfig builds the whole sound stack as modules (SOUND, SND, SND_SOC, SOUNDWIRE =m),
#     which caps every codec, macro and machine driver below them at =m: enable the parents too.
#   The audio DSP: ADSP boots through the PAS loader (QCOM_Q6V5_PAS, "qcom,sc8280xp-adsp-pas"),
#     talks GLINK over SMEM, and the q6 services are on the GPR bus (QCOM_APR also drives
#     "qcom,gpr"); pd-mapper serves its protection-domain lookups. The same loader and transport
#     boot SLPI for the sensors (QCOM_FASTRPC below). SYSMON relays subsystem shutdown events.
#   SND_HRTIMER, QCOM_Q6V5_ADSP (the non-PAS loader of other SoCs) and the rpmsg character
#     devices are kept built in as on the kernels tested so far.
./scripts/config --file "$OUT/.config" \
    `# Audio chain` \
    --enable SOUND --enable SND --enable SND_HRTIMER --enable SND_SOC \
    --enable SND_SOC_QCOM --enable SND_SOC_SC8280XP \
    --enable SOUNDWIRE --enable SOUNDWIRE_QCOM \
    --enable SND_SOC_LPASS_RX_MACRO --enable SND_SOC_LPASS_TX_MACRO \
    --enable SND_SOC_LPASS_VA_MACRO --enable SND_SOC_LPASS_WSA_MACRO \
    --enable SND_SOC_WCD938X_SDW \
    --enable PINCTRL_LPASS_LPI --enable PINCTRL_SC8280XP_LPASS_LPI \
    --enable SC_LPASSCC_8280XP --enable SND_SOC_WSA883X \
    --enable QRTR_SMD \
    `# DSP remoteprocs and transports` \
    --enable QCOM_Q6V5_PAS --enable QCOM_Q6V5_ADSP --enable QCOM_SYSMON \
    --enable RPMSG_QCOM_GLINK_SMEM --enable RPMSG_CHAR --enable RPMSG_CTRL \
    --enable QCOM_APR --enable QCOM_PD_MAPPER \
    `# Bluetooth profiles (hci0 already works; these were missing)` \
    --enable BT_RFCOMM --enable BT_RFCOMM_TTY --enable BT_HIDP --enable UHID \
    --enable HID_MULTITOUCH \
    `# Thermal sensors + memory bandwidth scaling + power stats` \
    --enable IIO --enable QCOM_SPMI_ADC5 --enable QCOM_VADC_COMMON \
    --enable QCOM_SPMI_TEMP_ALARM --enable QCOM_SPMI_ADC_TM5 --enable QCOM_ICC_BWMON \
    --enable QCOM_LMH --enable QCOM_SPM --enable QCOM_STATS --enable QCOM_SOCINFO \
    `# Android core: FUSE (external storage), TRNG, AF_ALG` \
    --enable FUSE_FS --enable HW_RANDOM --enable HW_RANDOM_ARM_SMCCC_TRNG \
    --enable CRYPTO_USER_API --enable CRYPTO_USER_API_HASH \
    --enable CRYPTO_USER_API_SKCIPHER --enable CRYPTO_HMAC \
    --enable CRYPTO_SHA512 --enable CRYPTO_CMAC --enable CRYPTO_CRC32C \
    --enable CRYPTO_AES_ARM64_NEON_BLK --enable CRYPTO_AES_ARM64_BS \
    `# Misc: external storage, keyboard LEDs, GENI DMA, i2c-dev` \
    --enable EXFAT_FS --enable LEDS_CLASS --enable INPUT_LEDS \
    --enable QCOM_GPI_DMA --enable I2C_CHARDEV --enable RESET_QCOM_PDC

# v1.0 AV-4: USB audio (snd-usb-audio). In buildbot's gaokun3_defconfig this is =m (:317);
# earlier release kernels only had =y by accident from a carried-over .config (v0.7.1), so a clean
# build from defconfig silently drops it to =m and USB audio devices do not appear. Enable =y and
# assert in MUST_Y. Kconfig (sound/usb/Kconfig):
#   SND_USB        :4  menuconfig bool, depends on USB, default y
#   SND_USB_AUDIO  :13 tristate, selects SND_HWDEP / SND_RAWMIDI / SND_PCM
# Intentionally left disabled: SND_USB_AUDIO_MIDI_V2 (:28, unused), SND_USB_AUDIO_QMI (:191, DSP
# USB audio offload requiring SND_SOC_USB + USB_XHCI_SIDEBAND and an ADSP topology path we lack).
# Reserving card0 for built-in audio is handled via cmdline snd_usb_audio.index in BoardConfig.mk.
./scripts/config --file "$OUT/.config" --enable SND_USB --enable SND_USB_AUDIO

# Culprit behind Bluetooth stack crashes (unrelated to HAL): RT cgroup bandwidth throttling.
# Observed error:
#   bluetooth: message_loop_thread.cc:291 EnableRealTimeScheduling:
#     unable to set SCHED_FIFO priority 1 for bt_main_thread, error: Operation not permitted
#   -> bluetooth::log::fatal -> com.android.bluetooth abort -> crash loop when toggling BT
# With CONFIG_RT_GROUP_SCHED=y + CGROUP_SCHED, non-root cpu cgroups default to rt_runtime_us=0,
# rejecting every sched_setscheduler(SCHED_FIFO) call with EPERM. Android does not use RT cgroups
# and GKI disables this option. (6.12+ also offers RT_GROUP_SCHED_DEFAULT_DISABLED, but disabling
# it outright is cleaner.)
./scripts/config --file "$OUT/.config" --disable RT_GROUP_SCHED

# --- Stage 6: Sensors (13th "=m pitfall") ---
# CONFIG_QCOM_FASTRPC is =m in buildbot defconfig, and Android loads no modules -> none of the four
# /dev/fastrpc-* nodes appear -> hexagonrpcd cannot start -> no sensors.
# The DT nodes (fastrpc + compute-cb@1/2/3 under remoteproc_slpi) and rpmsg channels are already
# present; nothing probes them when built as a module.
# Confirmed by insmod'ing a standalone fastrpc.ko (matching vermagic, signing disabled), which
# immediately created /dev/fastrpc-{sdsp,adsp,cdsp,cdsp-secure}. The real fix is =y here.
# We only use sdsp (SLPI); permissions are set in ueventd.gaokun3.rc.
# Full path and measured readings (Z ~ 9.87) are in docs/dev/sensors-ssc-protocol.md.
./scripts/config --file "$OUT/.config" --enable QCOM_FASTRPC

# --- Stage 6: EFI_ZBOOT (self-decompressing EFI kernel binary) ---
# The kernel resides as a file on the 300 MiB ESP alongside firmware's 73 MB Persisted_Capsules.bin;
# two uncompressed A/B Image copies (~39 MB each) would crowd the ESP.
# EFI_ZBOOT produces arch/arm64/boot/vmlinuz.efi (a self-decompressing PE, ~10+ MB) without
# affecting Image generation, so both remain available. Depends on EFI_GENERIC_STUB (already =y).
./scripts/config --file "$OUT/.config" --enable EFI_ZBOOT

# Display and GPU: gaokun3_defconfig builds msm DRM, the panel driver and the display/GPU clock
# controllers as modules; Android has no module loader, so without them there is no display.
# DRM_MSM depends on `QCOM_LLCC || QCOM_LLCC=n` and `QCOM_OCMEM || QCOM_OCMEM=n`
# (drivers/gpu/drm/msm/Kconfig): LLCC (the system cache the GPU and display allocate slices from)
# must be built in, and OCMEM, which SC8280XP lacks, must be off rather than =m, either of which
# would cap DRM_MSM at =m.
./scripts/config --file "$OUT/.config" \
    --enable DRM_MSM --enable DRM_PANEL_HIMAX_HX83121A \
    --enable SC_DISPCC_8280XP --enable SC_GPUCC_8280XP \
    --enable QCOM_LLCC --disable QCOM_OCMEM

# Since 2026-09-28 video codecs use qcom-iris; disable qcom-venus.
# Note: an older comment claimed iris could never bind here, which was wrong: v7.2-rc2
# iris_probe.c:372 matches "qcom,sm8250-venus", and upstream v7.3 defines sc8280xp's node as
# "qcom,sc8280xp-iris", "qcom,sm8250-venus", falling back to sm8250_data.
# Why VENUS must be disabled instead of keeping both:
#   - VENUS=y compiles but never binds the new iris node (misleading =y).
#   - Worse, VENUS=y + IRIS=n + new DT binds venus with sm8250_res (lacking cp_* config).
# Asserted in MUST_N so driver selection is unambiguous in .config.
./scripts/config --file "$OUT/.config" --disable VIDEO_QCOM_VENUS

# --- Stage 6 M14: Hardware video codecs (V4L2 M2M; Venus at M14, iris since #128) ---
# Verified prerequisites:
#   1. Clock controller is already in mainline: drivers/clk/qcom/videocc-sm8350.c matches
#      "qcom,sc8280xp-videocc" (:537 and :572).
#   2. dt-bindings header exists: include/dt-bindings/clock/qcom,sm8350-videocc.h.
#   3. Firmware is already installed: DTS points firmware-name to
#      qcom/sc8280xp/HUAWEI/gaokun3/qcvss8280.mbn (VSS = Video SubSystem, 2035748 bytes).
#
# Five symbols in this chain were =m in buildbot defconfig:
#   CONFIG_MEDIA_SUPPORT=m  VIDEO_DEV=m  VIDEOBUF2_DMA_CONTIG=m
#   V4L2_MEM2MEM_DEV=m      SM_VIDEOCC_8350=m
# Because Android loads no modules (/vendor/lib/modules absent, lsmod empty), all must be =y
# and asserted in MUST_Y.
#
# Dependencies (drivers/media/platform/qcom/iris/Kconfig, v7.2-rc2):
#   depends on VIDEO_DEV / ARCH_QCOM
#   select V4L2_MEM2MEM_DEV / QCOM_MDT_LOADER / QCOM_SCM / QCOM_UBWC_CONFIG / VIDEOBUF2_DMA_CONTIG
# WARNING: iris also has an implicit runtime dependency on PM_DEVFREQ: without it,
#   devfreq_recommended_opp() is a stub returning -EINVAL (include/linux/devfreq.h), causing every
#   power-on to fail. Asserted in MUST_Y below.
# Note: SM_VIDEOCC_8350 depends on `SM_GCC_8350 || SC_GCC_8280XP` (drivers/clk/qcom/Kconfig), so
#   SM_GCC_8350 can stay off (see the other SoCs' drivers below).
./scripts/config --file "$OUT/.config"     --enable MEDIA_SUPPORT     --enable MEDIA_PLATFORM_SUPPORT     --enable VIDEO_DEV     --enable V4L_MEM2MEM_DRIVERS     --enable VIDEOBUF2_DMA_CONTIG     --enable V4L2_MEM2MEM_DEV     --enable SM_VIDEOCC_8350     --enable VIDEO_QCOM_IRIS

# --- Stage 6 M22: Cameras (CAMSS + front/rear sensors) ---
# Front sensor is HI846 or S5K4H7; rear sensor is OV13B10 or S5K3L6, selected by board prober.
#
# Previously =m in defconfig:
#   I2C_QCOM_CCI=m  LEDS_GPIO=m  SC_CAMCC_8280XP=m  VIDEO_HI846=m  VIDEO_QCOM_CAMSS=m
# 2026-09-14 (15th "=m pitfall"): VIDEO_DW9714=m (rear OV13B10 focus VCM). When =m, ov13b10's
# lens-focus waits forever for vcm@c, blocking v4l2-async so neither camera exposes subdevs (#106).
# OV13B10 itself must also be =y (OF match added by camera patch queue).
# (VIDEOBUF2_DMA_SG is selected automatically by VIDEO_QCOM_CAMSS.)
#
# Already =y in base defconfig: MEDIA_CAMERA_SUPPORT, V4L_PLATFORM_DRIVERS, VIDEO_CAMERA_SENSOR,
# MEDIA_CONTROLLER, V4L2_FWNODE, VIDEO_V4L2_SUBDEV_API, IOMMU_DMA, LEDS_CLASS.
#
# Kconfig references:
#   drivers/media/platform/qcom/camss/Kconfig:1  VIDEO_QCOM_CAMSS
#     depends on V4L_PLATFORM_DRIVERS / VIDEO_DEV / (ARCH_QCOM && IOMMU_DMA)
#     select MEDIA_CONTROLLER / VIDEO_V4L2_SUBDEV_API / VIDEOBUF2_DMA_SG / V4L2_FWNODE
#   drivers/media/i2c/Kconfig:122                VIDEO_HI846
#     (under menuconfig VIDEO_CAMERA_SENSOR:28, depends on MEDIA_CAMERA_SUPPORT && I2C && HAVE_CLK)
#   drivers/i2c/busses/Kconfig:1050              I2C_QCOM_CCI
#   drivers/clk/qcom/Kconfig:819                 SC_CAMCC_8280XP (selects SC_GCC_8280XP)
#   drivers/leds/Kconfig:402                     LEDS_GPIO (privacy LED referenced by both sensors)
#
# Each camera port can be populated with one of two modules: HI846 or S5K4H7 on the front,
# OV13B10 or S5K3L6 on the rear. DT marks all sensor nodes "fail-needs-probe", and the board
# prober HUAWEI_GAOKUN3_CAMERA_PROBER powers each port and enables whichever node responds.
# If the prober is =m it never loads on Android and no camera node is enabled, so it must be =y.
# GPIO_SHARED_PROXY must also be =y: when two enabled nodes share a GPIO, gpiolib hands it out
# only through gpio-shared-proxy; if =m both devices defer indefinitely.
# VIDEO_QCOM_CAMSS implies PHY_QCOM_MIPI_CSI2, but the implied value comes from CAMSS=m in
# gaokun3_defconfig, so enable it explicitly. Only x1e80100 uses that PHY driver; CAMSS drives
# the SC8280XP CSIPHYs itself.
./scripts/config --file "$OUT/.config" \
    --enable VIDEO_QCOM_CAMSS --enable PHY_QCOM_MIPI_CSI2 \
    --enable HUAWEI_GAOKUN3_CAMERA_PROBER \
    --enable VIDEO_HI846 \
    --enable VIDEO_S5K4H7 \
    --enable GPIO_SHARED_PROXY \
    --enable VIDEO_OV13B10 \
    --enable VIDEO_S5K3L6 \
    --enable VIDEO_DW9714 \
    --enable I2C_QCOM_CCI \
    --enable SC_CAMCC_8280XP \
    --enable LEDS_GPIO

# Rear camera flash LED: attached to PMIC pmc8280c (PM8350C) flash channels 1+4, driven by
# drivers/leds/flash/leds-qcom-flash.c (LEDS_QCOM_FLASH, depends on LEDS_CLASS_FLASH).
# The GPIO93 gpio-led did not illuminate in testing and was removed from DT. Asserted here so a
# clean rebuild does not silently lose /sys/class/leds/white:flash.
./scripts/config --file "$OUT/.config" \
    --enable LEDS_CLASS_FLASH \
    --enable LEDS_QCOM_FLASH

# --- Power management debugging (keep enabled for diagnosing suspend regressions) ---
# /sys/power/pm_test requires CONFIG_PM_DEBUG (disabled by default); pm_test=devices was key to
# bisecting the s2idle hang down to dpm_suspend_start()/dpm_suspend_noirq() and a600000.usb role
# (fixed 2026-08-22, see docs/dev/deep-sleep.md). Keep these enabled for future suspend debugging:
#   PM_DEBUG          -> /sys/power/pm_test (freezer/devices/platform/processors/core) and pm_print_times
#   PM_SLEEP_DEBUG    -> /sys/power/pm_debug_messages
#   PM_ADVANCED_DEBUG -> per-device power/ sysfs attributes
#   DPM_WATCHDOG      -> panics with a backtrace if a device suspend/resume callback hangs,
#                        persisted via efi_pstore.
#
# WARNING: DPM_WATCHDOG depends on `PM_DEBUG && PSTORE && EXPERT` (kernel/power/Kconfig).
#   EXPERT was off by default, so `--enable DPM_WATCHDOG` alone silently did nothing; enable
#   EXPERT explicitly (it only unhides options without altering existing values).
#
# Note: PM_TRACE_RTC does not exist on arm64 (`depends on X86` in kernel/power/Kconfig), and
#   PM_TRACE has no prompt and is only selected by PM_TRACE_RTC. Use DPM_WATCHDOG + pstore instead.
#
# Keep DPM_WATCHDOG_TIMEOUT at 120 s in release kernels so slow legitimate callbacks do not false-panic.
# 2026-10-04 (issue #16): a temporary 10 s debug timeout persisted in a reused build tree .config
# because olddefconfig preserves existing integer values, causing release kernel #13 to panic 10 s
# after ath11k recovery failures. Set explicit values here and assert them below:
#   DPM_WATCHDOG_WARNING_TIMEOUT=60 (log stack trace without panicking at 60 s, panic at 120 s;
#     see kernel/power/Kconfig:271-283, drivers/base/power/main.c:595-619)
#   PANIC_TIMEOUT=10 (default 0 halts forever after panic in lib/Kconfig.debug:1109-1117, looking
#     like a dead freeze; 10 s gives efi_pstore time to write before rebooting; cmdline panic= still overrides).
./scripts/config --file "$OUT/.config" \
    --enable EXPERT \
    --enable PM_DEBUG \
    --enable PM_SLEEP_DEBUG \
    --enable PM_ADVANCED_DEBUG \
    --enable DPM_WATCHDOG \
    --set-val DPM_WATCHDOG_TIMEOUT 120 \
    --set-val DPM_WATCHDOG_WARNING_TIMEOUT 60 \
    --set-val PANIC_TIMEOUT 10

# --- Networking / diagnostics / compatibility (see docs/dev/release-checklist.md) ---
# All symbols below were =m or unset in release kernel #15 (v0.7.1 / 1.0.0-dev.2) and verified
# against v7.2-rc2 Kconfig (file:line noted per section).
#
# NET-3: USB Ethernet adapters and phone USB tethering (all =m in buildbot defconfig).
#   Android's EthernetTracker already watches (usb|eth)\d+; only the drivers were missing.
#   drivers/net/usb/Kconfig: USB_NET_DRIVERS:8 RTL8152:99 USBNET:132 AX8817X:166 AX88179_178A:198
#     CDCETHER:216 CDC_EEM:244 CDC_NCM:258 HUAWEI_CDC_NCM:278 RNDIS_HOST:399; MII in drivers/net/Kconfig:29.
#   CDC_NCM / HUAWEI_CDC_NCM: newer phones (including Huawei) tether over NCM rather than RNDIS.
#   Note: some RTL8153 revisions look for rtl_nic/ firmware but still operate without it.
./scripts/config --file "$OUT/.config" \
    --enable USB_NET_DRIVERS --enable USB_USBNET --enable MII \
    --enable USB_RTL8152 --enable USB_NET_AX8817X --enable USB_NET_AX88179_178A \
    --enable USB_NET_CDCETHER --enable USB_NET_CDC_EEM --enable USB_NET_CDC_NCM \
    --enable USB_NET_HUAWEI_CDC_NCM --enable USB_NET_RNDIS_HOST

# NET-8: Android networking config baseline, diffed against AOSP kernel/configs
#   b/android-6.12/android-base.config (commit bd79f386, networking subset only; non-networking
#   entries are mostly ACK-only or evaluated separately). User-visible impact when missing:
#   INET_ESP=m / INET6_ESP unset -> built-in IKEv2/IPsec VPN fails; INET_DIAG_DESTROY unset ->
#   netd cannot destroy stale sockets (SOCK_DESTROY); NET_CLS_BPF / NET_ACT_BPF / NET_SCH_INGRESS
#   unset -> tethering offload and clat tc-BPF fast paths fall back.
#   net/ipv4/Kconfig: NET_IPGRE_DEMUX:180 NET_IPVTI:304 INET_ESP:354 INET_UDP_DIAG:439 INET_DIAG_DESTROY:455
#   net/ipv6/Kconfig: IPV6_ROUTER_PREF:21 IPV6_ROUTE_INFO:31 IPV6_OPTIMISTIC_DAD:39 INET6_ESP:62
#     INET6_IPCOMP:102 IPV6_MIP6:112 IPV6_VTI:150
#   net/sched/Kconfig: NET_SCH_HTB:48 NET_SCH_TBF:134 NET_SCH_INGRESS:347 NET_CLS_U32:516 NET_CLS_BPF:562
#     NET_CLS_MATCHALL:582 NET_EMATCH:592 NET_EMATCH_U32:635 NET_CLS_ACT:702 NET_ACT_POLICE:715 NET_ACT_BPF:841
#   drivers/net/Kconfig: IFB:149 -- depends on `NET_ACT_MIRRED || NFT_FWD_NETDEV`; the AOSP fragment
#     omits NET_ACT_MIRRED (net/sched/Kconfig:742, enabled elsewhere in GKI), so enabling IFB alone is
#     silently dropped by olddefconfig (caught by assertions on 2026-10-05) -> enable NET_ACT_MIRRED too.
#   net/ipv4/netfilter/Kconfig: IP_NF_MATCH_ECN:154 IP_NF_MATCH_TTL:174 IP_NF_TARGET_NETMAP:244
#     IP_NF_SECURITY:313 IP_NF_ARPTABLES:327 IP_NF_ARPFILTER:343 IP_NF_ARP_MANGLE:357
#     (ARPTABLES/ARPFILTER depend on NETFILTER_XTABLES_LEGACY, already =y)
#   net/netfilter/Kconfig: NF_CONNTRACK_SECMARK:123 AMANDA:212 H323:239 IRC:258 NETBIOS_NS:277 PPTP:311
#     SANE:330; XT_TARGET_CLASSIFY:827 CONNSECMARK:849 CT:861 NFQUEUE:1002 TPROXY:1068 TRACE:1089
#     SECMARK:1101; XT_MATCH_CONNLIMIT:1228 HELPER:1338 IPRANGE:1365 LENGTH:1395 MAC:1414
#     STATISTIC:1597 STRING:1606 TIME:1629
#   crypto/Kconfig: CHACHA20POLY1305:752 MD5:885 XCBC:983 (IPsec AEAD / auth algorithms)
#   Omitted from baseline because they do not exist in this tree's Kconfig:
#     NETFILTER_XT_MATCH_QUOTA2_LOG (ACK sub-option; our quota2 port only defines
#     NETFILTER_XT_MATCH_QUOTA2), NF_CT_PROTO_DCCP, and NF_CT_PROTO_UDPLITE (removed in v7.2-rc2).
./scripts/config --file "$OUT/.config" \
    --enable INET_ESP --enable INET6_ESP --enable INET6_IPCOMP \
    --enable INET_DIAG_DESTROY --enable INET_UDP_DIAG \
    --enable IPV6_ROUTER_PREF --enable IPV6_ROUTE_INFO --enable IPV6_OPTIMISTIC_DAD \
    --enable IPV6_MIP6 --enable IPV6_VTI --enable NET_IPVTI --enable NET_IPGRE_DEMUX \
    --enable NET_SCH_HTB --enable NET_SCH_TBF --enable NET_SCH_INGRESS \
    --enable NET_CLS_U32 --enable NET_CLS_BPF --enable NET_CLS_MATCHALL \
    --enable NET_EMATCH --enable NET_EMATCH_U32 \
    --enable NET_CLS_ACT --enable NET_ACT_POLICE --enable NET_ACT_BPF \
    --enable NET_ACT_MIRRED --enable IFB \
    --enable IP_NF_MATCH_ECN --enable IP_NF_MATCH_TTL --enable IP_NF_TARGET_NETMAP \
    --enable IP_NF_SECURITY --enable IP_NF_ARPTABLES --enable IP_NF_ARPFILTER \
    --enable IP_NF_ARP_MANGLE \
    --enable NF_CONNTRACK_SECMARK --enable NF_CONNTRACK_AMANDA --enable NF_CONNTRACK_H323 \
    --enable NF_CONNTRACK_IRC --enable NF_CONNTRACK_NETBIOS_NS --enable NF_CONNTRACK_PPTP \
    --enable NF_CONNTRACK_SANE \
    --enable NETFILTER_XT_TARGET_CLASSIFY --enable NETFILTER_XT_TARGET_CONNSECMARK \
    --enable NETFILTER_XT_TARGET_CT --enable NETFILTER_XT_TARGET_NFQUEUE \
    --enable NETFILTER_XT_TARGET_TPROXY --enable NETFILTER_XT_TARGET_TRACE \
    --enable NETFILTER_XT_TARGET_SECMARK \
    --enable NETFILTER_XT_MATCH_CONNLIMIT --enable NETFILTER_XT_MATCH_HELPER \
    --enable NETFILTER_XT_MATCH_IPRANGE --enable NETFILTER_XT_MATCH_LENGTH \
    --enable NETFILTER_XT_MATCH_MAC --enable NETFILTER_XT_MATCH_STATISTIC \
    --enable NETFILTER_XT_MATCH_STRING --enable NETFILTER_XT_MATCH_TIME \
    --enable CRYPTO_CHACHA20POLY1305 --enable CRYPTO_MD5 --enable CRYPTO_XCBC

# The rest of the networking subset of the same android-base.config: connection tracking
# (NF_CONNTRACK is =m in gaokun3_defconfig, capping the helpers above and every conntrack-based
# match at =m), the mangle, nat and raw tables, the matches and targets used by netd's,
# tethering's and clat's rules, PF_KEY and XFRM for IPsec VPNs, and TUN, VETH and DUMMY.
# The options after "Not in android-base.config" are built in on the kernels tested so far.
./scripts/config --file "$OUT/.config" \
    --enable NF_CONNTRACK --enable NF_CONNTRACK_FTP --enable NF_CONNTRACK_TFTP --enable NF_CT_NETLINK \
    --enable IP_NF_MANGLE --enable IP_NF_NAT --enable IP_NF_RAW --enable IP_NF_MATCH_RPFILTER \
    --enable IP_NF_TARGET_MASQUERADE --enable IP_NF_TARGET_REDIRECT \
    --enable IP6_NF_MANGLE --enable IP6_NF_RAW --enable IP6_NF_MATCH_RPFILTER \
    --enable NETFILTER_XT_MATCH_COMMENT --enable NETFILTER_XT_MATCH_CONNMARK \
    --enable NETFILTER_XT_MATCH_CONNTRACK --enable NETFILTER_XT_MATCH_HASHLIMIT \
    --enable NETFILTER_XT_MATCH_LIMIT --enable NETFILTER_XT_MATCH_PKTTYPE \
    --enable NETFILTER_XT_MATCH_POLICY --enable NETFILTER_XT_MATCH_QUOTA \
    --enable NETFILTER_XT_MATCH_QUOTA2 --enable NETFILTER_XT_MATCH_SOCKET \
    --enable NETFILTER_XT_MATCH_STATE --enable NETFILTER_XT_MATCH_U32 \
    --enable NETFILTER_XT_TARGET_CONNMARK --enable NETFILTER_XT_TARGET_NFLOG \
    --enable NETFILTER_XT_TARGET_TCPMSS \
    --enable NET_KEY --enable XFRM_USER --enable XFRM_INTERFACE --enable XFRM_STATISTICS \
    --enable TUN --enable VETH --enable DUMMY \
    `# Not in android-base.config:` \
    --enable NF_TABLES \
    --enable NETFILTER_XT_MATCH_ADDRTYPE --enable NETFILTER_XT_MATCH_CGROUP \
    --enable NETFILTER_XT_MATCH_ESP --enable NETFILTER_XT_MATCH_MULTIPORT \
    --enable NETFILTER_XT_MATCH_TCPMSS \
    --enable NETFILTER_XT_TARGET_CHECKSUM --enable NETFILTER_XT_TARGET_LOG \
    --enable UNIX_DIAG --enable NET_KEY_MIGRATE

# android-base.config requires IP6_NF_NAT off (kernel/configs 7f38018): the CDD rules out NAT66
# address translation, and the tethering eBPF offload cannot handle it. gaokun3_defconfig has it
# =m. IP6_NF_TARGET_MASQUERADE depends on it; IPv4 NAT for tethering is unaffected.
./scripts/config --file "$OUT/.config" --disable IP6_NF_NAT

# ashmem (ported from the Android Common Kernel by the core patch queue): required by
# android-base.config. It sits under the STAGING menu, which gaokun3_defconfig leaves off.
./scripts/config --file "$OUT/.config" --enable STAGING --enable ASHMEM

# LIVE-8: Lockup detection (warn only, do not panic). Previously driver deadlocks froze the
#   device while hardware watchdogs kept getting petted, leaving zero backtraces in dmesg.
#   lib/Kconfig.debug: SOFTLOCKUP_DETECTOR:1123 BOOTPARAM_SOFTLOCKUP_PANIC:1150
#   DETECT_HUNG_TASK:1269 DEFAULT_HUNG_TASK_TIMEOUT:1284 BOOTPARAM_HUNG_TASK_PANIC:1300
#   (since 7.2, int count of hung tasks to trigger panic; 0 = do not panic).
#   Do not enable panic: long D-state waits (firmware loading, NVMe) would cause false panics;
#   leave pstore capture to hangdump / watchdog chains. HARDLOCKUP_DETECTOR needs pseudo-NMI on arm64.
#   Pin and assert both PANIC values so stray debug edits in a build tree are caught (#16 lesson).
./scripts/config --file "$OUT/.config" \
    --enable DETECT_HUNG_TASK --set-val DEFAULT_HUNG_TASK_TIMEOUT 120 \
    --set-val BOOTPARAM_HUNG_TASK_PANIC 0 \
    --enable SOFTLOCKUP_DETECTOR --set-val BOOTPARAM_SOFTLOCKUP_PANIC 0

# LIVE-12: ANON_VMA_NAME (mm/Kconfig:1365) -- used by scudo/ART to name anonymous mappings;
#   without it, dumpsys meminfo reports 0 for Java/Native heaps and lumps everything into Unknown.
# LIVE-13: LOG_BUF_SHIFT (init/Kconfig:804, range 12-25) 17 -> 19 (kernel ring buffer 128 KiB -> 512 KiB).
# PERF-11 / PWR-13: THERMAL_STATISTICS (drivers/thermal/Kconfig:29) -- exposes cooling_device*/stats
#   for inspecting throttling history.
# APP-17: ARMv8 deprecated instruction emulation (arch/arm64/Kconfig: ARMV8_DEPRECATED:1826
#   SWP_EMULATION:1840 CP15_BARRIER_EMULATION:1863 SETEND_EMULATION:1879), required =y on arm64
#   by AOSP b/android-6.12/android-base-conditional.xml:43-72. Controlled at runtime via abi.*
#   sysctls (SWP off by default); this device runs 32-bit zygote (app_process32).
./scripts/config --file "$OUT/.config" \
    --enable ANON_VMA_NAME \
    --set-val LOG_BUF_SHIFT 19 \
    --enable THERMAL_STATISTICS \
    --enable ARMV8_DEPRECATED --enable SWP_EMULATION \
    --enable CP15_BARRIER_EMULATION --enable SETEND_EMULATION

# Align THP, page reclaim, and writeback throttling with GKI (android17-6.18 gki_defconfig):
#   - THP set to madvise: anonymous memory uses 2 MiB hugepages only when marked via
#     madvise(MADV_HUGEPAGE). With "always", aligned anonymous mappings fault in hugepages
#     immediately and khugepaged collapses 4 KiB pages (including file mappings) in the
#     background, triggering compaction and raising anonymous RSS.
#     Runtime override: write "always" to /sys/kernel/mm/transparent_hugepage/enabled.
#   - MGLRU (LRU_GEN, LRU_GEN_ENABLED): multi-generational LRU page reclaim replacing the
#     active/inactive lists. Runtime disable: write "n" to /sys/kernel/mm/lru_gen/enabled.
#     Android 17 init.rc no longer modifies this node from DeviceConfig.
#   - Writeback throttling (BLK_WBT): compiled in but disabled by default (BLK_WBT_MQ=n; its
#     Kconfig default is y, so disable explicitly). When enabled, it lowers background writeback
#     queue depth if read latency exceeds the target (2 ms on non-rotational disks).
#     Runtime enable: write -1 to /sys/block/<dev>/queue/wbt_lat_usec (0 to disable).
./scripts/config --file "$OUT/.config" \
    --disable TRANSPARENT_HUGEPAGE_ALWAYS --enable TRANSPARENT_HUGEPAGE_MADVISE \
    --enable LRU_GEN --enable LRU_GEN_ENABLED \
    --enable BLK_WBT --disable BLK_WBT_MQ

# LIVE-5: BTF and userfaultfd.
#   - DEBUG_INFO_BTF (lib/Kconfig.debug:398): buildbot defconfig does not select a DWARF option,
#     so olddefconfig picks DEBUG_INFO_NONE=y, hiding DEBUG_INFO_BTF and omitting
#     /sys/kernel/btf/vmlinux; Android 16 timeInState.bpf and dmabufIter.bpf then fail with
#     "ESRCH: No BTF found". Enabling DEBUG_INFO_DWARF_TOOLCHAIN_DEFAULT only adds DWARF to the
#     intermediate vmlinux so pahole (dwarves >= 1.22, plus libelf-dev on host for resolve_btfids)
#     can emit the deduplicated .BTF section; objcopy -S still strips .debug_* from Image/vmlinuz.efi.
#   - USERFAULTFD (mm/Kconfig:1389): required by ART Concurrent Mark-Compact (CMC) GC; without it
#     ART falls back to Concurrent Copying (CC) GC.
./scripts/config --file "$OUT/.config" \
    --disable DEBUG_INFO_NONE \
    --disable DEBUG_INFO_REDUCED --disable DEBUG_INFO_SPLIT \
    --enable DEBUG_INFO_DWARF_TOOLCHAIN_DEFAULT --enable DEBUG_INFO_BTF \
    --enable USERFAULTFD

# --- 39-bit userspace mmap window (core patch queue, issue #17 / #19 / #20) ---
# Page tables remain 48-bit, while default 64-bit userspace allocations stay below 2^39
# (matching Android GKI's 39-bit layout).
# 2026-10-08 A/B: League of Legends: Wild Rift 7.3.0.2813 crashed after 2 s (il2cpp_init writing
# 0x10) on the original kernel and passed il2cpp_init with this enabled.
# Asserted in MUST_Y so a missing patch fails the build instead of silently producing a 48-bit window.
./scripts/config --file "$OUT/.config" --enable ARM64_USER_MMAP_WINDOW_39

# Stylus (M-Pencil, #26): secondary touch IC driver (input patch queue). Like the primary
# himax-spi driver, it must be =y (Android loads no modules); vendor gk3pend
# (device/huawei/gaokun3/stylus) translates its frames into stylus events.
# Because the pen driver depends on the primary touch driver in Kconfig, if the primary is =m
# the pen driver is demoted to =m too; explicitly enable and assert both.
./scripts/config --file "$OUT/.config" --enable TOUCHSCREEN_HIMAX_HX83121A_SPI
./scripts/config --file "$OUT/.config" --enable TOUCHSCREEN_HIMAX_HX83121A_PEN

# UCSI (Type-C ports: plug events, power role, orientation, DP): both ports' SBU switches
# (pi3usb102, usb0-sbu-mux / usb1-sbu-mux in DT) use gpio-sbu-mux. In buildbot config it is =m,
# so on Android typec_register_port defers forever waiting for orientation-switch (-EPROBE_DEFER),
# UCSI gives up after ~80 s ("PPM init failed, stop trying"), and /sys/class/typec stays empty
# (#27 / #112 / #118).
./scripts/config --file "$OUT/.config" --enable TYPEC_MUX_GPIO_SBU

# USB file transfer (MTP/PTP) and Settings USB preferences: UsbService only creates
# UsbDeviceManager when /sys/class/android_usb exists. Mainline lacks this class; our ec-usb
# patch adds it (state written by the USB port HAL).
./scripts/config --file "$OUT/.config" --enable USB_ANDROID_USB_STATE

# Fingerprint: /dev/gaokun3_fpcmd (fingerprint patch queue). Default n; Kconfig requires
# QCOM_QSEECOM and QCOM_SCM=y. Init only registers the character device; TA calls come via
# fingerprint HAL ioctls. The HAL reads board strap GPIOs 61/62 via gpio cdev to detect the
# sensor variant, so GPIO_CDEV must also be =y. sync-device-tree.sh and release.sh inspect the
# embedded kernel config to verify the fingerprint driver is present, requiring IKCONFIG.
./scripts/config --file "$OUT/.config" --enable QCOM_QSEECOM --enable GAOKUN3_FPCMD --enable GPIO_CDEV \
    --enable IKCONFIG

# Gamepads and HID peripherals: aligned with GKI (android17-6.18 gki_defconfig). AOSP
# android-base.config requires HID_PLAYSTATION, HID_SONY, and JOYSTICK_XPAD; built-in keylayouts
# (Vendor_054c_*.kl, Vendor_045e_*.kl, etc.) expect events from these drivers. Under hid-generic,
# button mappings are incomplete and rumble/LEDs/battery do not work; wired Xbox controllers
# (xpad) are not recognized at all.
#   - LEDS_CLASS_MULTICOLOR: required by HID_PLAYSTATION and HID_LOGITECH; if =m, olddefconfig
#     demotes both drivers to =m.
#   - HID_BATTERY_STRENGTH: registers HID battery reports as power_supply with scope=Device;
#     healthd's BatteryMonitor skips Device-scoped supplies so they are not treated as the tablet battery.
./scripts/config --file "$OUT/.config" \
    --enable LEDS_CLASS_MULTICOLOR \
    --enable INPUT_JOYSTICK --enable JOYSTICK_XPAD --enable JOYSTICK_XPAD_FF --enable JOYSTICK_XPAD_LEDS \
    --enable HID_PLAYSTATION --enable PLAYSTATION_FF --enable HID_SONY --enable SONY_FF \
    --enable HID_NINTENDO --enable NINTENDO_FF --enable HID_STEAM --enable HID_MICROSOFT \
    --enable HID_LOGITECH --enable HID_LOGITECH_DJ --enable HID_APPLE --enable HID_MAGICMOUSE \
    --enable HID_WACOM --enable HID_UCLOGIC --enable HID_BATTERY_STRENGTH

# Scheduler, power, and diagnostic options aligned with GKI:
#   - PM_USERSPACE_AUTOSLEEP: indicates suspend is driven by userspace (Android SystemSuspend).
#     Mainline random.c skips re-seeding CRNG on every resume; the other user (wireguard) is =m
#     and never loaded here.
#   - SCHED_AUTOGROUP: desktop per-session CFS grouping, disabled in GKI and effective only in
#     the root cpu cgroup. Only console services call setsid under init, whereas self-setsid
#     processes (such as adb shell sessions) would get separate shares differing from GKI.
#   - UCLAMP_BUCKETS_COUNT: buckets aggregate uclamp values; 5 buckets = 20% width vs 20 buckets
#     = 5% width (matching GKI). Narrower buckets reduce over-boosting when a higher-clamped task
#     leaves a bucket shared with other runnable tasks. Power HAL (power/powerhint.json) sets
#     cpu.uclamp.min for top-app and ADPF threads (which can collide in the same bucket) and
#     cpu.uclamp.max on battery for background and foreground_window (with 5 buckets, 80.66%
#     lands in the same bucket as 100%, keeping the cap lifted until the bucket drains).
#   - KFENCE: low-overhead sampling guard-page allocator reporting OOB/UAF without panicking.
#     Interval and object count match GKI (500 ms, 63 objects, ~0.5 MB pool).
#   - WQ_WATCHDOG: logs a warning and stack trace if a workqueue stalls >30 s; panic stays 0.
#   - CPU_IDLE_GOV_TEO, RCU_LAZY: compiled in only with default behavior unchanged, enabling
#     future power comparisons without rebuilding the kernel. menu (rating 20) still outranks
#     teo (19) unless cpuidle.governor=teo or /sys/devices/system/cpu/cpuidle/current_governor
#     selects it. RCU_LAZY_DEFAULT_OFF keeps lazy callbacks off unless rcutree.enable_rcu_lazy=1
#     is passed (and only applies to rcu_nocbs= CPUs).
#   - TASKS_TRACE_RCU_NO_MB: defaults to y on arm64 once RCU_EXPERT is enabled, dropping read-side
#     memory barriers in tasks-trace RCU. Pin to n to preserve non-RCU_EXPERT behavior.
#   - PREEMPT_DYNAMIC: lets preempt= on the command line override the preemption model. It now
#     defaults to y on arm64 (kernel/Kconfig.preempt); GKI (android16-6.12, where the arm64
#     default was still n) and the kernels tested so far fix the PREEMPT model at build time.
./scripts/config --file "$OUT/.config" \
    --enable PM_USERSPACE_AUTOSLEEP --disable SCHED_AUTOGROUP --set-val UCLAMP_BUCKETS_COUNT 20 \
    --enable KFENCE --set-val KFENCE_SAMPLE_INTERVAL 500 --set-val KFENCE_NUM_OBJECTS 63 \
    --enable WQ_WATCHDOG --set-val BOOTPARAM_WQ_STALL_PANIC 0 \
    --enable CPU_IDLE_GOV_TEO \
    --enable RCU_EXPERT --enable RCU_NOCB_CPU --enable RCU_LAZY --enable RCU_LAZY_DEFAULT_OFF \
    --disable TASKS_TRACE_RCU_NO_MB --disable PREEMPT_DYNAMIC

# Other Qualcomm SoCs' clock controllers, interconnect providers and platform drivers default to
# y on ARCH_QCOM (mostly `default ARCH_QCOM`; a few follow or are selected by such a driver), and
# gaokun3_defconfig does not turn them off, so a config started from it builds all of them into
# the kernel. Their compatibles never match on SC8280XP; keep them out of the image as on the
# kernels tested so far. Global clock controllers that other SoCs' =m clock drivers select stay
# =m, which adds nothing to the image (only vmlinuz.efi and the DTB are built). The list is fixed:
# check it again when moving to a new baseline.
OTHER_SOCS="
CLK_ELIZA_GCC CLK_GLYMUR_GCC CLK_HAWI_GCC CLK_KAANAPALI_GCC CLK_NORD_GCC
CLK_X1E80100_GCC CLK_X1E80100_TCSRCC
IPQ_APSS_5424 IPQ_APSS_PLL IPQ_GCC_5018 IPQ_GCC_5210 IPQ_GCC_5332 IPQ_GCC_5424 IPQ_GCC_6018
IPQ_GCC_8074 IPQ_GCC_9574
MSM_GCC_8916 MSM_GCC_8953 MSM_GCC_8976 MSM_GCC_8994 MSM_GCC_8996 MSM_GCC_8998
QCM_GCC_2290 QCS_GCC_404 QCS_GCC_615 QCS_GCC_8300 QDU_GCC_1000 SA_GCC_8775P
SC_GCC_7180 SC_GCC_7280 SC_GCC_8180X SDM_GCC_660 SDM_GCC_845 SDX_GCC_75
SM_GCC_4450 SM_GCC_6115 SM_GCC_6125 SM_GCC_6350 SM_GCC_6375 SM_GCC_7150 SM_GCC_8150 SM_GCC_8250
SM_GCC_8350 SM_GCC_8450 SM_GCC_8550 SM_GCC_8650 SM_GCC_8750 SM_GCC_MILOS
SM_TCSRCC_8550 SM_TCSRCC_8650
QCOM_A53PLL QCOM_CLK_APCC_MSM8996
INTERCONNECT_QCOM_ELIZA INTERCONNECT_QCOM_GLYMUR INTERCONNECT_QCOM_HAWI INTERCONNECT_QCOM_KAANAPALI
INTERCONNECT_QCOM_MILOS INTERCONNECT_QCOM_NORD INTERCONNECT_QCOM_QCS615 INTERCONNECT_QCOM_QCS8300
INTERCONNECT_QCOM_QDU1000 INTERCONNECT_QCOM_SA8775P INTERCONNECT_QCOM_SAR2130P
INTERCONNECT_QCOM_SC7180 INTERCONNECT_QCOM_SC7280 INTERCONNECT_QCOM_SC8180X
INTERCONNECT_QCOM_SDM670 INTERCONNECT_QCOM_SDM845 INTERCONNECT_QCOM_SDX75
INTERCONNECT_QCOM_SM6350 INTERCONNECT_QCOM_SM7150 INTERCONNECT_QCOM_SM8150 INTERCONNECT_QCOM_SM8250
INTERCONNECT_QCOM_SM8350 INTERCONNECT_QCOM_SM8450 INTERCONNECT_QCOM_SM8550 INTERCONNECT_QCOM_SM8650
INTERCONNECT_QCOM_SM8750 INTERCONNECT_QCOM_X1E80100
QCOM_MPM QCOM_SMSM
"
# shellcheck disable=SC2046 # one --disable per symbol
./scripts/config --file "$OUT/.config" $(printf -- '--disable %s ' $OTHER_SOCS)

# GCC_PLUGINS defaults to y whenever the compiler supports plugins (kernel.org cross toolchains do;
# distribution cross compilers only with their plugin development package). No plugin is enabled
# here, so turn it off to keep the generated config independent of the toolchain.
./scripts/config --file "$OUT/.config" --disable GCC_PLUGINS

# --- olddefconfig + assertions (guard against the "=m pitfall") ---
# Hit 13 times previously: `scripts/config --enable X` writes =y, but olddefconfig demotes it
# back to =m (or drops it) due to unsatisfied dependencies, silently omitting the driver on
# Android where no modules are loaded (/vendor/lib/modules absent, lsmod empty).
# Run olddefconfig inside this script (pinning ARCH=arm64) and assert required symbols immediately.
# ---- BakaSU (KernelSU fork, formerly ReSukiSU; root): enable only when drivers/kernelsu is present ----
# Auto-detect rather than requiring a flag that could be forgotten; see scripts/kernel-setup-bakasu.sh
# in gaokun-android for integration details.
KERNELSU=0
if [ -e drivers/kernelsu/Kconfig ]; then
    KERNELSU=1
    echo "== Detected drivers/kernelsu, enabling CONFIG_KSU (tracepoint hook) =="
    # KSU is tristate; Android loads no modules, so it must be --enable (=y), not --module.
    ./scripts/config --file "$OUT/.config" --enable KSU
    # Hook mode is a choice; pin tracepoint explicitly rather than relying on upstream default.
    ./scripts/config --file "$OUT/.config" --enable KSU_TRACEPOINT_HOOK
    # sys_enter tracepoint is provided by FTRACE_SYSCALLS (off by default here;
    # HAVE_SYSCALL_TRACEPOINTS=y only indicates arch support). Required by register_trace_prio_sys_enter.
    ./scripts/config --file "$OUT/.config" --enable FTRACE_SYSCALLS
    # KALLSYMS_ALL: BakaSU resolves several static selinux symbols (sel_handle_status_ops,
    # security_dump_masked_av, context_struct_compute_av, ...). With CONFIG_KALLSYMS_ALL=y,
    # Kbuild skips tools/static_export_check.mk instead of forcing 6 kernel source edits to strip
    # `static` under security/selinux/, avoiding rebase churn across kernel upgrades.
    ./scripts/config --file "$OUT/.config" --enable KALLSYMS_ALL
fi

echo "== Running olddefconfig (ARCH=arm64 required to avoid stripping arm64 symbols) =="
# WARNING: CROSS_COMPILE must be set so olddefconfig evaluates CC_HAS_* capability symbols with
#   the arm64 cross-compiler instead of host x86 gcc (which previously caused .config drift).
#   Overridable via CROSS_COMPILE=...; default matches buildbot CI.
CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
make ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" O="$OUT" olddefconfig >/dev/null || exit 1

MUST_Y="
BLK_DEV_DM SECURITY_SELINUX EROFS_FS F2FS_FS DM_VERITY PM_WAKELOCKS
CFG80211 MAC80211 ATH11K ATH11K_PCI PCI_PWRCTRL_PWRSEQ QRTR QRTR_SMD
CFG80211_CERTIFICATION_ONUS ATH_REG_DYNAMIC_USER_REG_HINTS
BT BT_QCA BT_HCIUART BT_HCIUART_QCA BT_RFCOMM BT_HIDP UHID
PINCTRL_LPASS_LPI PINCTRL_SC8280XP_LPASS_LPI SC_LPASSCC_8280XP
SND_SOC_SC8280XP SND_SOC_WSA883X SND_SOC_WCD938X SOUNDWIRE_QCOM
SND_SOC_LPASS_RX_MACRO SND_SOC_LPASS_TX_MACRO SND_SOC_LPASS_VA_MACRO
SND_SOC_LPASS_WSA_MACRO SND_SOC_QDSP6 QCOM_PD_MAPPER SND_USB SND_USB_AUDIO
FUSE_FS IIO QCOM_SPMI_ADC5 QCOM_SPMI_ADC_TM5 QCOM_FASTRPC
CPUSETS_V1 MEMCG_V1 UCLAMP_TASK UCLAMP_TASK_GROUP EFI_ZBOOT EFI_STUB EFI_GENERIC_STUB EFI_VARS_PSTORE_DEFAULT_DISABLE
SWAP ZRAM ZRAM_BACKEND_LZ4
TRANSPARENT_HUGEPAGE_MADVISE LRU_GEN LRU_GEN_ENABLED BLK_WBT
MEDIA_SUPPORT MEDIA_PLATFORM_SUPPORT VIDEO_DEV V4L_MEM2MEM_DRIVERS
VIDEOBUF2_DMA_CONTIG V4L2_MEM2MEM_DEV SM_VIDEOCC_8350 VIDEO_QCOM_IRIS
PM_DEVFREQ PM_OPP PM_GENERIC_DOMAINS_OF QCOM_UBWC_CONFIG QCOM_MDT_LOADER QCOM_SCM INTERCONNECT_QCOM_SC8280XP QCOM_RPMHPD
VIDEO_QCOM_CAMSS HUAWEI_GAOKUN3_CAMERA_PROBER VIDEO_HI846 VIDEO_S5K4H7 GPIO_SHARED_PROXY VIDEO_OV13B10 VIDEO_S5K3L6 VIDEO_DW9714 I2C_QCOM_CCI SC_CAMCC_8280XP LEDS_GPIO LEDS_CLASS_FLASH LEDS_QCOM_FLASH
VIDEOBUF2_DMA_SG MEDIA_CAMERA_SUPPORT V4L_PLATFORM_DRIVERS VIDEO_CAMERA_SENSOR
EXPERT PM_DEBUG PM_SLEEP_DEBUG PM_ADVANCED_DEBUG DPM_WATCHDOG
SQUASHFS NTFS3_FS NLS_UTF8 ISO9660_FS
USB_NET_DRIVERS USB_USBNET MII USB_RTL8152 USB_NET_AX8817X USB_NET_AX88179_178A
ARM64_USER_MMAP_WINDOW_39
USB_NET_CDCETHER USB_NET_CDC_EEM USB_NET_CDC_NCM USB_NET_HUAWEI_CDC_NCM USB_NET_RNDIS_HOST
USB_CONFIGFS_RNDIS USB_CONFIGFS_F_MIDI USB_F_MIDI
INET_ESP INET6_ESP INET6_IPCOMP INET_DIAG_DESTROY INET_UDP_DIAG
IPV6_ROUTER_PREF IPV6_ROUTE_INFO IPV6_OPTIMISTIC_DAD IPV6_MIP6 IPV6_VTI NET_IPVTI NET_IPGRE_DEMUX
NET_SCH_HTB NET_SCH_TBF NET_SCH_INGRESS NET_CLS_U32 NET_CLS_BPF NET_CLS_MATCHALL
NET_EMATCH NET_EMATCH_U32 NET_CLS_ACT NET_ACT_POLICE NET_ACT_BPF NET_ACT_MIRRED IFB
IP_NF_MATCH_ECN IP_NF_MATCH_TTL IP_NF_TARGET_NETMAP IP_NF_SECURITY IP_NF_ARPTABLES IP_NF_ARPFILTER IP_NF_ARP_MANGLE
NF_CONNTRACK_SECMARK NF_CONNTRACK_AMANDA NF_CONNTRACK_H323 NF_CONNTRACK_IRC NF_CONNTRACK_NETBIOS_NS
NF_CONNTRACK_PPTP NF_CONNTRACK_SANE
NETFILTER_XT_TARGET_CLASSIFY NETFILTER_XT_TARGET_CONNSECMARK NETFILTER_XT_TARGET_CT
NETFILTER_XT_TARGET_NFQUEUE NETFILTER_XT_TARGET_TPROXY NETFILTER_XT_TARGET_TRACE NETFILTER_XT_TARGET_SECMARK
NETFILTER_XT_MATCH_CONNLIMIT NETFILTER_XT_MATCH_HELPER NETFILTER_XT_MATCH_IPRANGE NETFILTER_XT_MATCH_LENGTH
NETFILTER_XT_MATCH_MAC NETFILTER_XT_MATCH_STATISTIC NETFILTER_XT_MATCH_STRING NETFILTER_XT_MATCH_TIME
CRYPTO_CHACHA20POLY1305 CRYPTO_MD5 CRYPTO_XCBC
DETECT_HUNG_TASK SOFTLOCKUP_DETECTOR ANON_VMA_NAME THERMAL_STATISTICS
DEBUG_INFO_BTF USERFAULTFD
ARMV8_DEPRECATED SWP_EMULATION CP15_BARRIER_EMULATION SETEND_EMULATION
TOUCHSCREEN_HIMAX_HX83121A_SPI TOUCHSCREEN_HIMAX_HX83121A_PEN TYPEC_MUX_GPIO_SBU USB_ANDROID_USB_STATE
QCOM_QSEECOM GAOKUN3_FPCMD GPIO_CDEV IKCONFIG
LEDS_CLASS_MULTICOLOR INPUT_JOYSTICK JOYSTICK_XPAD JOYSTICK_XPAD_FF JOYSTICK_XPAD_LEDS
HID_PLAYSTATION PLAYSTATION_FF HID_SONY SONY_FF HID_NINTENDO NINTENDO_FF HID_STEAM HID_MICROSOFT
HID_LOGITECH HID_LOGITECH_DJ HID_APPLE HID_MAGICMOUSE HID_WACOM HID_UCLOGIC HID_BATTERY_STRENGTH
PM_USERSPACE_AUTOSLEEP KFENCE WQ_WATCHDOG CPU_IDLE_GOV_TEO RCU_NOCB_CPU RCU_LAZY RCU_LAZY_DEFAULT_OFF
SOUND SND SND_SOC SND_SOC_QCOM SOUNDWIRE SND_SOC_WCD938X_SDW
QCOM_Q6V5_PAS QCOM_SYSMON RPMSG_QCOM_GLINK_SMEM QCOM_APR
DRM_MSM DRM_PANEL_HIMAX_HX83121A SC_DISPCC_8280XP SC_GPUCC_8280XP QCOM_LLCC
IP_NF_IPTABLES_LEGACY IP6_NF_IPTABLES_LEGACY FTRACE BPF_EVENTS BPF_LSM
NF_CONNTRACK NF_CONNTRACK_FTP NF_CONNTRACK_TFTP NF_CT_NETLINK
IP_NF_MANGLE IP_NF_NAT IP_NF_RAW IP_NF_MATCH_RPFILTER IP_NF_TARGET_MASQUERADE IP_NF_TARGET_REDIRECT
IP6_NF_MANGLE IP6_NF_RAW IP6_NF_MATCH_RPFILTER
NETFILTER_XT_MATCH_COMMENT NETFILTER_XT_MATCH_CONNMARK NETFILTER_XT_MATCH_CONNTRACK
NETFILTER_XT_MATCH_HASHLIMIT NETFILTER_XT_MATCH_LIMIT NETFILTER_XT_MATCH_PKTTYPE
NETFILTER_XT_MATCH_POLICY NETFILTER_XT_MATCH_QUOTA NETFILTER_XT_MATCH_QUOTA2
NETFILTER_XT_MATCH_SOCKET NETFILTER_XT_MATCH_STATE NETFILTER_XT_MATCH_U32
NETFILTER_XT_TARGET_CONNMARK NETFILTER_XT_TARGET_NFLOG NETFILTER_XT_TARGET_TCPMSS
NET_KEY XFRM_USER XFRM_INTERFACE XFRM_STATISTICS TUN VETH DUMMY STAGING ASHMEM
"
bad=0
# Only assert KSU when BakaSU is wired into the kernel tree.
if [ "$KERNELSU" = 1 ]; then
    MUST_Y="$MUST_Y KSU FTRACE_SYSCALLS KALLSYMS KALLSYMS_ALL"
    # KSU_TRACEPOINT_HOOK is a bool choice; assert separately.
    grep -q '^CONFIG_KSU_TRACEPOINT_HOOK=y' "$OUT/.config" || {
        echo "  ✗ CONFIG_KSU_TRACEPOINT_HOOK is not y -- hook mode changed"; bad=1; }
fi
for s in $MUST_Y; do
    v=$(grep -E "^CONFIG_$s=" "$OUT/.config" | cut -d= -f2)
    case "$v" in
        y) ;;
        m) echo "  ✗ CONFIG_$s=m  <- Android loads no modules, must be =y"; bad=1 ;;
        *)
            echo "  ✗ CONFIG_$s missing/disabled (value='$v')"
            if [ "$s" = "DEBUG_INFO_BTF" ] && grep -qx 'CONFIG_PAHOLE_VERSION=0' "$OUT/.config"; then
                echo "    (host lacks pahole >= 1.22, so olddefconfig dropped DEBUG_INFO_BTF; install the dwarves package)"
            fi
            bad=1
            ;;
    esac
done
# Negative assertions: these must be disabled (RT_GROUP_SCHED and VIDEO_QCOM_VENUS actively break
# Android, QCOM_OCMEM=m would cap DRM_MSM at =m, android-base.config requires IP6_NF_NAT off;
# see the notes above for the rest).
MUST_N="RT_GROUP_SCHED VIDEO_QCOM_VENUS SCHED_AUTOGROUP TASKS_TRACE_RCU_NO_MB PREEMPT_DYNAMIC
QCOM_OCMEM GCC_PLUGINS IP6_NF_NAT"
for s in $MUST_N; do
    if grep -qE "^CONFIG_$s=(y|m)" "$OUT/.config"; then
        echo "  ✗ CONFIG_$s is enabled -- must be =n (see comments in this script)"; bad=1
    fi
done
for s in $OTHER_SOCS; do
    if grep -qx "CONFIG_$s=y" "$OUT/.config"; then
        echo "  ✗ CONFIG_$s=y -- another SoC's driver built into the image"; bad=1
    fi
done
# Value assertions: guard against stale debug values carried over in reused .config files (issue #16).
for kv in DPM_WATCHDOG_TIMEOUT=120 DPM_WATCHDOG_WARNING_TIMEOUT=60 PANIC_TIMEOUT=10 \
          LOG_BUF_SHIFT=19 DEFAULT_HUNG_TASK_TIMEOUT=120 \
          BOOTPARAM_HUNG_TASK_PANIC=0 BOOTPARAM_SOFTLOCKUP_PANIC=0 \
          ARCH_MMAP_RND_BITS_MAX=24 UCLAMP_BUCKETS_COUNT=20 \
          KFENCE_SAMPLE_INTERVAL=500 KFENCE_NUM_OBJECTS=63 BOOTPARAM_WQ_STALL_PANIC=0; do
    if ! grep -qx "CONFIG_$kv" "$OUT/.config"; then
        echo "  ✗ expected CONFIG_$kv, got '$(grep -E "^CONFIG_${kv%%=*}=" "$OUT/.config")'"; bad=1
    fi
done
# Compiling AppArmor into the kernel is harmless, but listing it in CONFIG_LSM displaces SELinux.
if grep -qE "^CONFIG_LSM=.*apparmor" "$OUT/.config"; then
    echo "  ✗ CONFIG_LSM contains apparmor -- displaces selinux and kills Android init"; bad=1
fi
if ! grep -qE "^CONFIG_LSM=.*selinux" "$OUT/.config"; then
    echo "  ✗ CONFIG_LSM does not contain selinux -- selinuxfs will not register"; bad=1
fi

if [ $bad -ne 0 ]; then
    echo "Assertion failed: the symbols above will silently drop hardware support or break Android." >&2
    exit 1
fi
echo "== Assertions passed: $(echo $MUST_Y | wc -w) required =y, $(echo $MUST_N | wc -w) required =n," \
    "$(echo $OTHER_SOCS | wc -w) other SoCs' drivers not built in =="

echo "Wrote $OUT/.config and ran olddefconfig. Optional spot check:"
echo "  grep -E '^CONFIG_(BLK_DEV_DM|SECURITY_SELINUX|LSM|USB_CONFIGFS_F_FS)=' $OUT/.config"
echo
echo "Verify at runtime after booting (checking .config alone is not sufficient):"
echo "  cat /sys/kernel/security/lsm       # must contain selinux"
echo "  ls -d /sys/fs/selinux              # must exist"
echo "  ls -l /dev/mapper/control          # must exist"
