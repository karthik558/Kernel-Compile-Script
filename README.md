# Kernel Compile Script

Automated setup, build, and packaging scripts for the **RyZeN** kernel (**Xiaomi Sweet / SM7150 / ARM64**), designed for an **Ubuntu ARM64 VM on Apple Silicon (Parallels Desktop + Rosetta)**.

## Files

- `setup-kernel.sh` — Sets up the Ubuntu ARM64 environment (host dependencies, AMD64 runtime libs, SSH), clones the kernel source, Android Clang `r596125`, and `AnyKernel3`, and installs `build.sh`.
- `build.sh` — Interactive panel for compiling, packaging, caching, diagnostics, and Git workflows.

## Requirements

- **Ubuntu ARM64 (`aarch64`)** VM on Parallels Desktop with AMD64/Rosetta configured ([Parallels KB 129871](https://kb.parallels.com/en/129871))
- **Non-root user** with `sudo` access
- **GitHub SSH key** with access to the private `karthik558/SM7150-4.14-RyZeN` repository
- **35+ GiB free disk space** recommended

## Quick Start

```bash
git clone https://github.com/karthik558/Kernel-Compile-Script.git
cd Kernel-Compile-Script
chmod +x setup-kernel.sh build.sh
bash setup-kernel.sh
```

During setup, select a full clone (`01`) for development or a shallow clone (`02`, `--depth=1`) for build-only usage.

To refresh only `~/workspace/build.sh` (creates a timestamped backup):

```bash
bash setup-kernel.sh --panel-only
```

Launch the panel:

```bash
cd ~/workspace
./build.sh
```

## Capabilities

- **Builds & packaging:** Incremental and clean builds (`CLEAN` confirmation), defconfig generation, and verified AnyKernel3 flashable ZIP creation.
- **Hybrid toolchain:** Android Clang `r596125` (`LLVM=1 LLVM_IAS=1`) for target compilation paired with native ARM64 GCC/G++ for host tools.
- **Performance & logs:** RAM-aware automatic job sizing, compressed `ccache` (`10G` limit), per-operation cache stats, and timestamped build/packaging summaries.
- **Rosetta & Git utilities:** Built-in preflight checks, Rosetta AOT cache repair (`RESET` confirmation), and a separate Git submenu for branch management, `upstream` diffs, signature checks, and guarded pushes (`PUSH` confirmation).

## Defaults

| Setting | Value |
| --- | --- |
| Kernel repository | `karthik558/SM7150-4.14-RyZeN` (`17.0`) |
| Defconfig | `vendor/sweet_user_defconfig` |
| AnyKernel3 | `karthik558/AnyKernel3` (`sweet`) |
| Toolchain | Android Clang `r596125` (`android-17.0.0_r1`) |
| Timezone | `Asia/Kolkata` (override via `TZ=UTC ./build.sh`) |
| Output | `~/workspace/output/RyZeN-Sweet-YYYYMMDD-HHMMSS.zip` |
