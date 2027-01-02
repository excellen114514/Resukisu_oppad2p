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

4. **电池驱动栈的 fw_devlink 修复**：
   - 反复验证的结论：电池不可读与 LTO 模式（ThinLTO/FullLTO）**无关**。ThinLTO 与 FullLTO 产物都会出现同样的问题。
   - 根因：`nopmi-chg` 的 platform 设备被 fw_devlink 以 `supplier 0-0060 not ready` 阻塞（`0-0060` 是 `wusb3801@60`），而 `wusb3801x` 的 probe 第一步就是 `power_supply_get_by_name("usb")`，取不到就返回 `-EPROBE_DEFER`；`usb`/`battery` 两个 power_supply 恰恰由 `nopmi-chg` 自己注册，形成循环等待。`bq2589x`（`bbc`）与 `sh366101`（`bms`）其实已经正常绑定并持续上报电量/电流，只是上层 `battery` 节点缺失，health HAL 只能报告.level=0 / present=false。
   - 版本差异：原厂 `5.15.74–5.15.120` 的 `drivers/of/property.c` 对此属性匹配的是单数 `io-channel`，不会把设备树里的 `io-channels` 建为 probe 依赖；`5.15.150` 起（本构建的 `5.15.223` 也包含）改为匹配复数 `io-channels`。本仓库通过 `patches/xun/0001-of-property-fw-devlunk-ignore-io-channels.patch` 恢复单数名称，让 `nopmi-chg` 先 probe 并注册 `battery`/`usb`，随后 `wusb3801` 自动 probe 成功。
   - 该补丁由 GitHub Actions 的 “Patch fw_devlink io-channels false dependency” 步骤和本地脚本共同应用，并断言结果已生效；补丁不匹配时会直接失败，避免静默回退。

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

## 3.1 验证电池驱动的设备端检查

刷入后可在设备上执行（需要 root）：

```bash
su -c 'ls /sys/class/power_supply'                  # 应出现 battery、usb、bbc、bms
su -c 'cat /sys/class/power_supply/battery/capacity'
su -c 'dumpsys battery'                             # level 应为真实值，present: true
su -c 'cat /sys/kernel/debug/devices_deferred'      # 应不再有 0-0060 / nopmi-chg
```

如果只在设备上看到 `bbc`、`bms` 而没有 `battery`，且如下命令显示
`0-0060` 与 `soc:qcom,nopmi-chg platform: supplier 0-0060 not ready`，
说明内核仍然把 `io-channels` 当成了 fw_devlink 依赖，需要确认刷入的镜像包含本补丁：

```bash
su -c 'cat /sys/kernel/debug/devices_deferred'
```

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
