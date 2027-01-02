#!/usr/bin/env bash
# ==============================================================================
# Reproducible GKI 5.15 + BakaSU (Tracepoint Syscall Redirect Hook, NO SUSFS)
# Build Script for Xiaomi Redmi Pad SE (xun / SM6225) — Evolution X (Android 14)
#
# Usage:
#   bash scripts/xun/build_xun_bakasu_gki.sh
#
# Optional environment variables:
#   WORKDIR         Build workspace directory (default: ./build_xun_workspace)
#   KERNEL_BRANCH   AOSP kernel/common branch (default: android13-5.15-2026-12)
#   KSU_REF         Baka-SU/BakaSU branch/tag/commit (default: main)
#   KERNEL_SUFFIX   LOCALVERSION suffix (default: -android13-8-bakasu)
#   CLANG_DIR       Path to pre-downloaded AOSP clang-r450784e (auto-downloaded if unset)
#   JOBS            Parallel make jobs (default: nproc)
# ==============================================================================
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORKDIR="${WORKDIR:-${REPO_ROOT}/build_xun_workspace}"
KERNEL_BRANCH="${KERNEL_BRANCH:-android13-5.15-2026-12}"
KSU_REF="${KSU_REF:-main}"
KERNEL_SUFFIX="${KERNEL_SUFFIX:--android13-8-bakasu}"
JOBS="${JOBS:-$(nproc)}"

AOSP_KERNEL_REPO="https://android.googlesource.com/kernel/common"
AOSP_CLANG_URL="https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86/+archive/refs/heads/master-kernel-build-2022/clang-r450784e.tar.gz"
AOSP_MKBOOTIMG_REPO="https://android.googlesource.com/platform/system/tools/mkbootimg"
BAKASU_REPO="https://github.com/Baka-SU/BakaSU.git"
AK3_REPO="https://github.com/Kernel-SU/AnyKernel3.git"
AK3_BRANCH="master"

CLANG_DIR="${CLANG_DIR:-${WORKDIR}/toolchain/clang-r450784e}"
MKBOOTIMG_DIR="${WORKDIR}/toolchain/mkbootimg"
KERNEL_DIR="${WORKDIR}/common"
OUT_DIR="${KERNEL_DIR}/out"
DIST_DIR="${WORKDIR}/dist"

mkdir -p "${WORKDIR}" "${DIST_DIR}"

echo "============================================================"
echo " Device        : Xiaomi Redmi Pad SE (xun / SM6225)"
echo " Target ROM    : Evolution X (Android 14 / GKI 2.0 5.15)"
echo " Kernel Branch : ${KERNEL_BRANCH} (KMI android13-8)"
echo " BakaSU Ref    : ${KSU_REF} (Tracepoint Hook, NO SUSFS)"
echo " Workspace     : ${WORKDIR}"
echo "============================================================"

# 1. Toolchain (AOSP clang-r450784e / LLVM 14.0.7 — matches stock xun GKI compiler)
if [ ! -x "${CLANG_DIR}/bin/clang" ]; then
  echo "[1/7] Downloading AOSP clang-r450784e..."
  mkdir -p "${CLANG_DIR}"
  curl -fL --proto '=https' --tlsv1.2 "${AOSP_CLANG_URL}" | tar -xz -C "${CLANG_DIR}"
fi
"${CLANG_DIR}/bin/clang" --version | head -n 1

if [ ! -f "${MKBOOTIMG_DIR}/mkbootimg.py" ]; then
  echo "[1/7] Cloning AOSP mkbootimg..."
  git clone --depth=1 "${AOSP_MKBOOTIMG_REPO}" "${MKBOOTIMG_DIR}"
fi

# 2. Kernel source (AOSP GKI android13-5.15)
if [ ! -d "${KERNEL_DIR}/.git" ]; then
  echo "[2/7] Cloning AOSP kernel/common (${KERNEL_BRANCH})..."
  git clone --depth=1 -b "${KERNEL_BRANCH}" "${AOSP_KERNEL_REPO}" "${KERNEL_DIR}"
else
  echo "[2/7] Reusing existing kernel tree at ${KERNEL_DIR}"
fi

# 2.5 修复 xun 电池栈 fw_devlink 死锁：5.15.150+ 会把 DT 的复数 io-channels
# 识别为 probe 依赖，生成 nopmi-chg -> wusb3801 的强制链接；而 wusb3801 的
# probe 又等待 nopmi-chg 注册的 "usb" power_supply，导致两者永久 defer，
# "battery" 永不注册。恢复原厂 5.15.x 的单数 io-channel 匹配去掉该假依赖。
FW_DEVLINK_PATCH="${REPO_ROOT}/patches/xun/0001-of-property-fw-devlunk-ignore-io-channels.patch"
if git -C "${KERNEL_DIR}" apply --reverse --check "${FW_DEVLINK_PATCH}" 2>/dev/null; then
  echo "  fw_devlink io-channels patch already applied"
else
  git -C "${KERNEL_DIR}" apply --check "${FW_DEVLINK_PATCH}"
  git -C "${KERNEL_DIR}" apply "${FW_DEVLINK_PATCH}"
fi
grep -q 'DEFINE_SIMPLE_PROP(io_channels, "io-channel", "#io-channel-cells")' "${KERNEL_DIR}/drivers/of/property.c" \
  || { echo "ERROR: fw_devlink io-channels patch did not take effect"; exit 1; }

# 3. Integrate BakaSU (full clone required because kernel/Kbuild counts git commits)
echo "[3/7] Setting up BakaSU (${KSU_REF})..."
if [ ! -d "${WORKDIR}/KernelSU/.git" ]; then
  git clone "${BAKASU_REPO}" "${WORKDIR}/KernelSU"
fi
(
  cd "${WORKDIR}"
  bash "${WORKDIR}/KernelSU/kernel/setup.sh" "${KSU_REF}"
)
[ -L "${KERNEL_DIR}/drivers/kernelsu" ] || { echo "ERROR: drivers/kernelsu symlink missing"; exit 1; }
grep -q 'kernelsu' "${KERNEL_DIR}/drivers/Makefile" || { echo "ERROR: drivers/Makefile not updated"; exit 1; }
grep -q 'drivers/kernelsu/Kconfig' "${KERNEL_DIR}/drivers/Kconfig" || { echo "ERROR: drivers/Kconfig not updated"; exit 1; }

KSU_COMMIT="$(git -C "${WORKDIR}/KernelSU" rev-parse --short=8 HEAD)"
KSU_COUNT="$(git -C "${WORKDIR}/KernelSU" rev-list --count HEAD)"
KSU_VERSION="$((30000 + KSU_COUNT + 700))"
echo "  -> BakaSU HEAD=${KSU_COMMIT}, versionCode=${KSU_VERSION}"

# 4. Configure gki_defconfig (GKI Tracepoint Syscall Redirect Hook, NO SUSFS)
echo "[4/7] Applying BakaSU GKI defconfig fragment..."
DEFCONFIG="${KERNEL_DIR}/arch/arm64/configs/gki_defconfig"
git -C "${KERNEL_DIR}" checkout -- arch/arm64/configs/gki_defconfig

# Keep CONFIG_DEBUG_INFO / CONFIG_DEBUG_INFO_BTF intact so struct module layout
# matches stock xun android13-8 vendor modules (module_layout=0x0222dd63).
sed -i -E '/^(# )?CONFIG_(LTO_CLANG_FULL|LTO_CLANG_THIN|KSU|KSU_MULTI_MANAGER_SUPPORT|KSU_TRACEPOINT_HOOK|KSU_MANUAL_HOOK|KSU_SUSFS|KSU_FULL_NAME_FORMAT|LOCALVERSION|LOCALVERSION_AUTO|TRIM_UNUSED_KSYMS)(=| is not set)/d' "${DEFCONFIG}"
cat "${REPO_ROOT}/configs/xun/bakasu_gki.fragment" >> "${DEFCONFIG}"
if [ "${KERNEL_SUFFIX}" != "-android13-8-bakasu" ]; then
  sed -i "s|^CONFIG_LOCALVERSION=.*|CONFIG_LOCALVERSION=\"${KERNEL_SUFFIX}\"|" "${DEFCONFIG}"
fi

# Commit changes in common so scripts/setlocalversion does not append '+'
git -C "${KERNEL_DIR}" config user.name >/dev/null 2>&1 || git -C "${KERNEL_DIR}" config user.name "builder"
git -C "${KERNEL_DIR}" config user.email >/dev/null 2>&1 || git -C "${KERNEL_DIR}" config user.email "builder@local"
git -C "${KERNEL_DIR}" add -A
git -C "${KERNEL_DIR}" commit -m "xun: integrate BakaSU (GKI 5.15 Tracepoint Hook, no SUSFS)" >/dev/null 2>&1 || true

# 5. Generate & verify .config hard gates
echo "[5/7] Generating .config and running hard verification gates..."
export PATH="${CLANG_DIR}/bin:${PATH}"
if command -v ccache >/dev/null 2>&1; then
  MAKE_CC="ccache clang"
else
  MAKE_CC="clang"
fi

make -C "${KERNEL_DIR}" O="${OUT_DIR}" \
  ARCH=arm64 LLVM=1 LLVM_IAS=1 CC="${MAKE_CC}" LD=ld.lld \
  CROSS_COMPILE=aarch64-linux-gnu- \
  gki_defconfig

assert_on() {
  grep -q "^CONFIG_${1}=y$" "${OUT_DIR}/.config" || {
    echo "ERROR: Expected CONFIG_${1}=y in out/.config"
    exit 1
  }
}

assert_off() {
  if grep -q "^CONFIG_${1}=y$" "${OUT_DIR}/.config"; then
    echo "ERROR: Expected CONFIG_${1} NOT enabled in out/.config"
    exit 1
  fi
}

# BakaSU GKI (Tracepoint Hook, NO Manual Hook, NO SUSFS)
assert_on KSU
assert_on KSU_TRACEPOINT_HOOK
assert_on KSU_MULTI_MANAGER_SUPPORT
assert_off KSU_MANUAL_HOOK
assert_off KSU_SUSFS

# GKI 2.0 KMI & tracepoint prerequisites
assert_on LTO_CLANG_THIN
assert_on CFI_CLANG
assert_on CFI_CLANG_SHADOW
assert_on DEBUG_INFO
assert_on DEBUG_INFO_BTF
assert_on DEBUG_INFO_BTF_MODULES
assert_on MODVERSIONS
assert_on LD_IS_LLD
assert_on SMP
assert_on PREEMPT
assert_on MODULE_UNLOAD
assert_on KALLSYMS
assert_on KALLSYMS_ALL
assert_on TRACEPOINTS
assert_on HAVE_SYSCALL_TRACEPOINTS
assert_on KPROBES
assert_on KRETPROBES
assert_off TRIM_UNUSED_KSYMS

echo "  -> All Kconfig hard gates PASSED (BakaSU Tracepoint Hook ON, SUSFS OFF, KMI ABI intact)"

# 6. Compile Image
echo "[6/7] Building GKI kernel Image (-j${JOBS})..."
make -C "${KERNEL_DIR}" O="${OUT_DIR}" \
  -j"${JOBS}" \
  ARCH=arm64 LLVM=1 LLVM_IAS=1 CC="${MAKE_CC}" LD=ld.lld OBJCOPY=llvm-objcopy \
  CROSS_COMPILE=aarch64-linux-gnu- \
  LOCALVERSION="" \
  KCFLAGS="-D__ANDROID_COMMON_KERNEL__" \
  Image

IMAGE="${OUT_DIR}/arch/arm64/boot/Image"
SYMVERS="${OUT_DIR}/vmlinux.symvers"
SYSMAP="${OUT_DIR}/System.map"
KERNEL_RELEASE="$(cat "${OUT_DIR}/include/config/kernel.release")"

[ -f "${IMAGE}" ] || { echo "ERROR: Image not produced"; exit 1; }
[ -s "${SYMVERS}" ] || { echo "ERROR: vmlinux.symvers missing"; exit 1; }
grep -q ' ksu_syscall_hook_manager_init$' "${SYSMAP}" || { echo "ERROR: ksu_syscall_hook_manager_init missing in System.map"; exit 1; }
grep -q ' ksu_sys_enter_handler' "${SYSMAP}" || { echo "ERROR: ksu_sys_enter_handler missing in System.map"; exit 1; }
if grep -qi 'susfs' "${SYSMAP}"; then
  echo "ERROR: Unexpected SUSFS symbols found in System.map"
  exit 1
fi

echo "  -> Kernel release: ${KERNEL_RELEASE}"
ls -lh "${IMAGE}" "${SYMVERS}" "${SYSMAP}"

# KMI/CRC gate against xun Evolution X stock vendor modules
CRC_TSV="${REPO_ROOT}/configs/xun/xun-evox-crc.tsv"
EXPORTS_TXT="${REPO_ROOT}/configs/xun/xun-evox-module-exports.txt"
if [ -f "${CRC_TSV}" ]; then
  echo "  -> Verifying KMI/CRC compatibility against ${CRC_TSV}..."
  python3 "${REPO_ROOT}/scripts/xun/verify_kmi_crc.py" --check "${SYMVERS}" "${CRC_TSV}" "${EXPORTS_TXT}"
fi

# 7. Package outputs: raw Image, GKI v4 boot.img, and AnyKernel3 zip
echo "[7/7] Packaging Image, GKI v4 boot.img, and AnyKernel3 zip..."
cp "${IMAGE}" "${DIST_DIR}/Image"

# GKI v4 boot.img (matches bangprovn/android_device_xiaomi_xun BoardConfig.mk:
# BOARD_BOOT_HEADER_VERSION := 4, BOARD_KERNEL_IMAGE_NAME := Image, ramdisk in init_boot)
python3 "${MKBOOTIMG_DIR}/mkbootimg.py" \
  --header_version 4 \
  --kernel "${IMAGE}" \
  --os_version 14.0.0 \
  --os_patch_level 2024-07 \
  -o "${DIST_DIR}/boot.img"

AK3_DIR="${WORKDIR}/AnyKernel3"
rm -rf "${AK3_DIR}"
git clone --depth=1 -b "${AK3_BRANCH}" "${AK3_REPO}" "${AK3_DIR}"
grep -q '5\.1\*)' "${AK3_DIR}/anykernel.sh" || {
  echo "ERROR: AnyKernel3 version gate does not allow 5.15 kernels"
  exit 1
}
sed -i "s/^kernel\.string=.*/kernel.string=Redmi Pad SE (xun) Evolution X BakaSU GKI 5.15 (${KERNEL_RELEASE})/" "${AK3_DIR}/anykernel.sh"
rm -rf "${AK3_DIR}/.git"
cp "${IMAGE}" "${AK3_DIR}/Image"

ZIP_NAME="AK3_BakaSU_${KSU_VERSION}_noSUSFS_RedmiPadSE_xun_${KERNEL_RELEASE}.zip"
(
  cd "${AK3_DIR}"
  zip -r9 "${DIST_DIR}/${ZIP_NAME}" . -x "*.git*" -x "*.zip"
)

BT_MOD_NAME="KSU_Module_EvoX92_BT_Fix_RedmiPadSE_xun_v1.0.0.zip"
(
  cd "${REPO_ROOT}/modules/xun/evox92_bt_fix"
  zip -r9 "${DIST_DIR}/${BT_MOD_NAME}" . -x "*.git*" -x "*.zip"
)

echo "============================================================"
echo " Build & packaging complete!"
echo "   Kernel Release   : ${KERNEL_RELEASE}"
echo "   Raw Image        : ${DIST_DIR}/Image"
echo "   GKI v4 boot.img  : ${DIST_DIR}/boot.img"
echo "   AnyKernel3 Zip   : ${DIST_DIR}/${ZIP_NAME}"
echo "   EvoX 9.2 BT Fix  : ${DIST_DIR}/${BT_MOD_NAME}"
echo "============================================================"
sha256sum "${DIST_DIR}/Image" "${DIST_DIR}/boot.img" "${DIST_DIR}/${ZIP_NAME}" "${DIST_DIR}/${BT_MOD_NAME}"
