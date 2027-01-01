# Xiaomi Redmi Pad SE (`xun`) — Evolution X (Android 14) BakaSU GKI 5.15 集成与构建说明

## 1. 设备与内核基线确认

- **设备**：Xiaomi Redmi Pad SE（代号 `xun`，SoC：Qualcomm SM6225 / Snapdragon 680）
- **目标系统**：Evolution X（Android 14，例如 Evolution X 8.3 / 9.2）
- **设备树参考**：`bangprovn/android_device_xiaomi_xun`（分支 `14.0`）
  - `BoardConfig.mk` 使用 `TARGET_FORCE_PREBUILT_KERNEL := true`、`BOARD_BOOT_HEADER_VERSION := 4`、`BOARD_INIT_BOOT_HEADER_VERSION := 4`、`BOARD_KERNEL_IMAGE_NAME := Image`。
  - `boot` 分区仅存放未压缩 ARM64 GKI 内核 `Image`（`ramdisk_size=0`），generic ramdisk 位于 `init_boot`，SM6225 厂商 `.ko` 模块位于 `vendor_boot` / `vendor_dlkm` / `system_dlkm`。
- **原厂/Evolution X 内核核对**：
  - 底包 `V816.0.3.0.UMUCNXM` (`OS1.0.3.0.UMUCNXM`) 对应的预编译内核版本串为：
    `Linux version 5.15.94-android13-8-00005-g40fadd7dbb9e-ab11219645 (Android (8508608, based on r450784e) clang version 14.0.7, LLD 14.0.7)`
  - 属于标准 Google 认证 **AOSP GKI 2.0 `android13-5.15`**（冻结 KMI `android13-8`，厂商模块 `module_layout = 0x0222dd63`）。
- **本集成采用的内核源码与 defconfig**：
  - **内核源码仓库**：`https://android.googlesource.com/kernel/common`
  - **分支**：`android13-5.15-2026-12`（Linux `5.15.223`，同属冻结 `android13-8` KMI，也支持切换至 `android13-5.15-lts`）
  - **defconfig**：`arch/arm64/configs/gki_defconfig` + `configs/xun/bakasu_gki.fragment`
  - **工具链**：AOSP 官方 `clang-r450784e`（Android clang 14.0.7 / LLD 14.0.7，与 Evolution X 预编译内核完全一致）

## 2. BakaSU 集成方式（GKI 2.0 路径，未集成 SUSFS）

严格遵循 BakaSU 官方文档（`bakasu.org` / `Baka-SU/BakaSU`）的 GKI 2.0 集成规范：

1. **接入源码树**：通过 `Baka-SU/BakaSU` 官方 `kernel/setup.sh` 完整克隆 `KernelSU`（保留 `.git` 以供 `kernel/Kbuild` 计算 `KSU_VERSION`），创建 `drivers/kernelsu -> ../../KernelSU/kernel` 软链并在 `drivers/Makefile` 与 `drivers/Kconfig` 中注册。
2. **启用 Tracepoint Syscall Redirect Hook（禁用 Manual Hook 与 SUSFS）**：
   `configs/xun/bakasu_gki.fragment` 中显式落定：
   ```ini
   CONFIG_KSU=y
   CONFIG_KSU_TRACEPOINT_HOOK=y
   CONFIG_KSU_MULTI_MANAGER_SUPPORT=y
   # CONFIG_KSU_MANUAL_HOOK is not set
   # CONFIG_KSU_SUSFS is not set
   ```
   GKI 2.0 5.15 `gki_defconfig` 原生具备 `CONFIG_TRACEPOINTS=y`、`CONFIG_HAVE_SYSCALL_TRACEPOINTS=y`、`CONFIG_KPROBES=y`、`CONFIG_KRETPROBES=y`、`CONFIG_KALLSYMS_ALL=y`，无需对内核核心 C 文件打任何 Manual Hook 或 SUSFS 补丁。
3. **KMI / ABI 兼容性保护**：
   - 采用 BakaSU 官方 GKI 指南推荐的 `CONFIG_LTO_CLANG_THIN=y`（ThinLTO），并保持 `CONFIG_CFI_CLANG=y`、`CONFIG_CFI_CLANG_SHADOW=y`、`CONFIG_DEBUG_INFO=y`、`CONFIG_DEBUG_INFO_BTF=y`、`CONFIG_DEBUG_INFO_BTF_MODULES=y`、`CONFIG_MODVERSIONS=y`、`CONFIG_SMP=y`、`CONFIG_PREEMPT=y`、`CONFIG_MODULE_UNLOAD=y` 完整开启（`DEBUG_INFO_BTF_MODULES` 直接影响 `struct module` 布局与 `module_layout` CRC，不可关闭），同时关闭 `CONFIG_TRIM_UNUSED_KSYMS` 以确保导出符号面是原厂的超集。
   - 构建完成后自动运行 `scripts/xun/verify_kmi_crc.py`，逐项比对 `out/vmlinux.symvers` 与 Evolution X 底包全部 459 个厂商 `.ko` 模块的导入符号 CRC 基线（`configs/xun/xun-evox-crc.tsv`），确保 **0 CRC 不符、0 未解析符号缺口**。

## 3. 可复现构建步骤

### 方式一：本地一键复现

在 Ubuntu 24.04（建议 >= 16 GiB RAM，磁盘空闲 >= 15 GiB）执行：

```bash
sudo apt-get update && sudo apt-get install -y \
  build-essential flex bison libssl-dev libelf-dev bc cpio kmod ccache \
  zip unzip lz4 rsync dwarves python3 git curl jq binutils

bash scripts/xun/build_xun_bakasu_gki.sh
```

可选环境变量：
- `KERNEL_BRANCH`：默认 `android13-5.15-2026-12`（可改为 `android13-5.15-lts`）
- `KSU_REF`：默认 `main`（可指定 BakaSU tag/commit）
- `KERNEL_SUFFIX`：默认 `-android13-8-bakasu`
- `CLANG_DIR`：已存在的 AOSP `clang-r450784e` 路径（未设置时脚本自动下载）

核心编译命令（脚本内部实际执行）：

```bash
export PATH="<clang-r450784e>/bin:$PATH"
make -C common O=out ARCH=arm64 LLVM=1 LLVM_IAS=1 CC=clang LD=ld.lld \
  CROSS_COMPILE=aarch64-linux-gnu- gki_defconfig
make -C common O=out -j"$(nproc)" ARCH=arm64 LLVM=1 LLVM_IAS=1 \
  CC=clang LD=ld.lld OBJCOPY=llvm-objcopy CROSS_COMPILE=aarch64-linux-gnu- \
  LOCALVERSION="" KCFLAGS="-D__ANDROID_COMMON_KERNEL__" Image
```

### 方式二：GitHub Actions 云端构建

在仓库 **Actions → `BakaSU_Redmi_Pad_SE_xun` → Run workflow** 中点击运行即可。

## 4. 构建产物路径与刷入方式

本地构建产物位于 `build_xun_workspace/dist/`（GitHub Actions 位于 `dist/` 并上传为 Artifact）：

| 产物 | 路径 | 说明 |
|------|------|------|
| 未压缩内核镜像 | `dist/Image` | ARM64 GKI 5.15 原始内核（可直接替换 `device/xiaomi/xun-kernel/kernel`） |
| GKI v4 引导镜像 | `dist/boot.img` | `mkbootimg --header_version 4 --kernel Image` 生成，适配 `xun` 的 `boot` 分区 |
| AnyKernel3 卡刷包 | `dist/AK3_BakaSU_*_noSUSFS_RedmiPadSE_xun_*.zip` | 基于 `Kernel-SU/AnyKernel3`，保留设备原 `boot` 头与参数，仅替换内核 `Image` |
| EvoX 9.2 蓝牙修复模块 | `dist/KSU_Module_EvoX92_BT_Fix_RedmiPadSE_xun_v1.0.0.zip` | BakaSU / KernelSU 模块，通过 `sepolicy.rule` 恢复 `hal_audio_sysbta` 权限，免重编 ROM 修复 Evolution X 9.2 蓝牙音频 |

### 刷入参考（请先备份当前 `boot` 分区）

- **AnyKernel3（推荐）**：在已解锁设备的 Recovery（如 TWRP/OrangeFox）或支持 AK3 的管理器中直刷 `AK3_BakaSU_*_noSUSFS_RedmiPadSE_xun_*.zip`。
- **Fastboot**：
  ```bash
  fastboot flash boot boot.img
  fastboot reboot
  ```
- 重启进入系统后，安装并打开 BakaSU Manager（或官方 KernelSU Manager，已开启 `CONFIG_KSU_MULTI_MANAGER_SUPPORT=y`）确认状态为 **Working / GKI**。

### Evolution X 9.2 蓝牙音频修复说明

- **故障根因**：`bangprovn/android_device_xiaomi_xun` 提交 `95ba268d`（Evolution X 9.2 构建前）从 `sepolicy/private/hal_audio_sysbta.te` 中移除了 `hal_server_domain(hal_audio_sysbta, hal_audio)` 与 `vendor_default_prop` 读取权限，导致 `system.bt-audio-hal`（`/system/bin/hw/android.hardware.bluetooth.audio-service-system`）在 SELinux enforcing 模式下无法向 `servicemanager` / `hwservicemanager` 注册 `sysbta` 蓝牙音频服务。
- **修复方式**：刷入本仓库产出的 BakaSU 内核后，在 BakaSU Manager（或 KernelSU Manager）→ **模块** 中安装 `KSU_Module_EvoX92_BT_Fix_RedmiPadSE_xun_v1.0.0.zip` 并重启即可生效（`sepolicy.rule` 在启动期通过内核 SEPolicy 热补丁恢复 `halserverdomain` / `hal_audio` / `hal_audio_server` 属性与 Binder/HwBinder 权限，`service.sh` 会在开机后兜底确认 `IBluetoothAudioProviderFactory/sysbta` 已注册）。
