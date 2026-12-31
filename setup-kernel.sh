#!/usr/bin/env bash
# RyZeN / Xiaomi Sweet — Ubuntu ARM64 + Parallels Rosetta setup.
# Run as your normal Ubuntu user. No Docker and no destructive migration.
set -Eeuo pipefail
trap 'echo "Setup stopped near line $LINENO. Existing repositories and build outputs are retained." >&2' ERR
die(){ echo "ERROR: $*" >&2; exit 1; }
say(){ printf '\n==> %s\n' "$*"; }
ask(){ local a; read -r -p "$1 [y/N] " a || return 1; [[ "$a" = y || "$a" = Y ]]; }

[[ "$(uname -s)" = Linux && "$(uname -m)" = aarch64 ]] || die "Run inside your ARM64 Ubuntu VM, not on your Mac."
[[ $EUID -ne 0 ]] || die "Run as your normal Ubuntu user, not sudo or root."
. /etc/os-release
[[ "${ID:-}" = ubuntu ]] || die "This installer is intended for Ubuntu."
ROOT="$HOME/workspace"
SRC="$ROOT/kernel_xiaomi_sweet"
KERNEL_URL=git@github.com:karthik558/SM7150-4.14-RyZeN.git
KERNEL_BRANCH=17.0
TC="$ROOT/kernel_compiler/clang"
CLANG="$TC/clang-r596125/bin/clang"
AK="$ROOT/AnyKernel3"
AK_URL=https://github.com/karthik558/AnyKernel3.git
AK_BRANCH=sweet
CONFIG="$SRC/arch/arm64/configs/vendor/sweet_user_defconfig"
PANEL_ONLY=0
case "${1:-}" in
  '') ;;
  --panel-only) PANEL_ONLY=1;;
  *) die "Usage: bash setup-kernel.sh [--panel-only]";;
esac
[[ $# -le 1 ]] || die "Unexpected arguments"
mkdir -p "$ROOT" "$ROOT/output/logs" "$ROOT/kernel_compiler/ccache"
ROOT="$(cd "$ROOT" && pwd -P)"
say "Ubuntu $VERSION_ID | $(uname -m) | user $(id -un)"
echo "Workspace: $ROOT"
CPU_COUNT=$(getconf _NPROCESSORS_ONLN 2>/dev/null || nproc)
MEM_KB=$(awk '/MemTotal:/{print $2}' /proc/meminfo)
AUTO_JOBS=$(( (MEM_KB - 2 * 1024 * 1024) / (1280 * 1024) ))
(( AUTO_JOBS < 1 )) && AUTO_JOBS=1
(( AUTO_JOBS > CPU_COUNT )) && AUTO_JOBS=$CPU_COUNT
(( AUTO_JOBS > 8 )) && AUTO_JOBS=8
echo "Detected CPUs: $CPU_COUNT | RAM-aware recommended jobs: $AUTO_JOBS"
free -h
df -h "$ROOT"

# Never replace or switch an existing template silently.
ensure_anykernel(){
  local top remote branch
  if [[ ! -e "$AK" && ! -L "$AK" ]]; then
    git clone --branch "$AK_BRANCH" --single-branch "$AK_URL" "$AK" || return 1
  fi
  top=$(git -C "$AK" rev-parse --show-toplevel 2>/dev/null) || { echo "AnyKernel3 is not a Git checkout: $AK"; return 1; }
  [[ "$top" = "$(cd "$AK" && pwd -P)" ]] || { echo "AnyKernel3 is not a separate Git checkout"; return 1; }
  remote=$(git -C "$AK" remote get-url origin) || return 1
  branch=$(git -C "$AK" branch --show-current) || return 1
  case "${remote%.git}" in
    https://github.com/karthik558/AnyKernel3|git@github.com:karthik558/AnyKernel3|ssh://git@github.com/karthik558/AnyKernel3|ssh://git@ssh.github.com:443/karthik558/AnyKernel3|ssh://git@github.com:443/karthik558/AnyKernel3) ;;
    *) echo "Wrong AnyKernel3 origin: $remote. Expected $AK_URL. Existing files retained."; return 1;;
  esac
  [[ "$branch" = "$AK_BRANCH" ]] || { echo "AnyKernel3 must be on branch $AK_BRANCH (current: ${branch:-detached}). Existing files retained."; return 1; }
  [[ -f "$AK/anykernel.sh" ]] || { echo "Missing AnyKernel3 template: $AK/anykernel.sh"; return 1; }
  echo "AnyKernel3 ready: $AK_URL ($AK_BRANCH)"
}

# Choose clone depth only for a new source checkout. Existing Git data is untouched.
clone_kernel_source(){
  local choice
  printf '\n%s\n' '=== RyZeN KERNEL SOURCE SETUP ===' \
    '01 Local development — full history, all branches and normal tags' \
    '02 Build only — shallow clone (depth 1, branch 17.0)' \
    '00 Cancel setup'
  printf 'Repository: %s\n' "$KERNEL_URL"
  echo "Private repository: your Ubuntu GitHub SSH key must already have access."
  while true; do
    read -r -p 'Select clone mode: ' choice || die "No clone mode selected."
    case "$choice" in
      1|01)
        echo "Cloning full repository history. This may take longer and use more disk space."
        git clone --no-single-branch --branch "$KERNEL_BRANCH" "$KERNEL_URL" "$SRC" || die "Full clone failed. Check GitHub SSH access, network and disk space."
        break;;
      2|02)
        echo "Cloning the latest commit of $KERNEL_BRANCH for build-only use."
        git clone --depth=1 --single-branch --branch "$KERNEL_BRANCH" "$KERNEL_URL" "$SRC" || die "Shallow clone failed. Check GitHub SSH access, network and disk space."
        break;;
      0|00) die "Kernel clone cancelled.";;
      *) echo "Invalid choice. Enter 01, 02 or 00.";;
    esac
  done
  # The private RyZeN source already contains the user's committed configuration.
  # Do not edit localversion or any other tracked file during setup.
  printf 'Shallow repository: %s\n' "$(git -C "$SRC" rev-parse --is-shallow-repository)"
}

if (( PANEL_ONLY == 0 )); then
  say "Installing native ARM64 development packages"
  sudo -v
  # Wait for unattended-upgrades. Do not kill apt or remove its locks.
  sudo apt-get update
  sudo apt-get -o DPkg::Lock::Timeout=600 install -y \
    openssh-server openssh-client git curl wget ca-certificates nano \
    build-essential bc bison flex libssl-dev libelf-dev libncurses-dev \
    ccache zip unzip python3 python-is-python3 perl jq rsync device-tree-compiler \
    lz4 zstd cpio file xz-utils kmod tar gzip diffutils
  [[ "$(/usr/bin/gcc -dumpmachine)" = aarch64* ]] || die "Native ARM64 GCC not detected."
  printf '#include <sys/types.h>\nint main(void){return 0;}\n' | /usr/bin/gcc -x c -fsyntax-only -

  say "Checking AMD64 userspace support for the Android compiler"
  if ! dpkg --print-foreign-architectures | grep -qx amd64; then
    die "AMD64 repositories are not configured. Follow Parallels' Rosetta setup first: https://kb.parallels.com/en/129871"
  fi
  if [[ -x "$CLANG" ]] && "$CLANG" --version; then
    echo "Existing translated Clang is working; keeping its installed libraries."
  else
    for pkg in libc6:amd64 libstdc++6:amd64 libgcc-s1:amd64 zlib1g:amd64; do
      candidate=$(apt-cache policy "$pkg" | awk '/Candidate:/{print $2; exit}')
      [[ -n "$candidate" && "$candidate" != '(none)' ]] || die "$pkg unavailable. Check Parallels AMD64 repository setup; no APT sources were changed by this script."
    done
    sudo apt-get -o DPkg::Lock::Timeout=600 install -y libc6:amd64 libstdc++6:amd64 libgcc-s1:amd64 zlib1g:amd64
  fi

  say "Enabling SSH for remote development"
  # Socket-activated Ubuntu installations may not have started sshd yet.
  [[ -d /run/sshd ]] || sudo install -d -m 0755 /run/sshd
  sudo /usr/sbin/sshd -t
  sudo systemctl enable --now ssh
  # Preserve the user's existing SSH key and authentication settings.
  sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub || true

  say "Preparing the kernel source"
  if [[ ! -e "$SRC" && ! -L "$SRC" ]]; then
    clone_kernel_source
  else
    echo "Existing kernel source retained: $SRC"
    echo "Existing branches, history, configuration and remotes are unchanged."
  fi
  git -C "$SRC" rev-parse --is-inside-work-tree >/dev/null
  git -C "$SRC" status --short --branch
  [[ -f "$CONFIG" ]] || die "Missing defconfig: $CONFIG"
  [[ "$(git -C "$SRC" branch --show-current)" = 17.0 ]] || echo "WARNING: branch differs from 17.0. No branch was changed."
  grep -E '^CONFIG_LOCALVERSION=' "$CONFIG" || true
  grep -q '^CONFIG_LOCALVERSION=".*RyZeN.*"' "$CONFIG" || echo "WARNING: defconfig does not contain the expected RyZeN localversion; no changes were made."

  say "Checking the original Android Clang r596125 toolchain"
  if [[ ! -e "$TC" ]]; then
    free_kb=$(df -Pk "$ROOT" | awk 'NR==2{print $4}')
    if (( free_kb < 35 * 1024 * 1024 )); then
      echo "The LLVM checkout is large; allow room for the kernel build and cache as well."
      ask "Disk has less than 35 GiB free. Continue with the compiler download?" || die "Compiler download skipped."
    fi
    git clone --depth=1 --single-branch -b android-17.0.0_r1 https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86 "$TC"
  else
    echo "Existing toolchain retained: $TC"
  fi
  [[ -x "$CLANG" ]] || die "Expected compiler missing: $CLANG. Existing compiler directory was not modified."
  if ! "$CLANG" --version; then
    echo "WARNING: compiler did not start. If it reports Failed to map AOT header, the panel has a manual Rosetta cache repair option."
    die "Clang must run before building. Check Rosetta support at https://kb.parallels.com/en/129871"
  fi
  say "Checking AnyKernel3"
  ensure_anykernel || die "AnyKernel3 checkout needs attention. Existing files retained."
  say "Testing ARM64 XZ compression and recovery conversion"
  [[ -x "$AK/tools/xz2gz" ]] && grep -q '^restore_kernel()' "$AK/anykernel.sh" ||
    die "Missing XZ recovery support. Update the AnyKernel3 sweet checkout."
  XZ_DEFAULTS= XZ_OPT= xz -T1 --check=crc32 --arm64 --lzma2=preset=8 -c "$AK/anykernel.sh" |
    "$AK/tools/xz2gz" | gzip -dc | cmp - "$AK/anykernel.sh" ||
    die "Recovery conversion failed. Check ARM64 XZ support and AnyKernel3 tools/xz2gz."
else
  say "Panel-only update: no APT, SSH, repository, or toolchain changes"
fi

# Both variants use the same panel. Check its source dependencies before
# offering to replace a working installation, including in panel-only mode.
for required in scripts/sweet-variants.sh arch/arm64/configs/vendor/sweet_user_defconfig \
                arch/arm64/configs/vendor/sweet_ksu.config drivers/kernelsu/Kconfig; do
  [[ -s "$SRC/$required" ]] || die "Missing $required. Use the updated 17.0 kernel checkout at $SRC."
done
bash -n "$SRC/scripts/sweet-variants.sh" || die "Invalid Sweet variant helper."
[[ -x "$SRC/scripts/extract-ikconfig" ]] || die "Missing executable scripts/extract-ikconfig in $SRC."
grep -Fxq 'CONFIG_KSU=y' "$SRC/arch/arm64/configs/vendor/sweet_ksu.config" ||
  die "KernelSU Next is missing from the Sweet KSU config fragment."

say "Installing the Ubuntu RyZeN build panel"
if [[ ! -e "$ROOT/build.sh" ]] || ask "Replace the current build.sh (a timestamped backup will be made)?"; then
  [[ ! -L "$ROOT/build.sh" ]] || die "build.sh is a symlink; refusing to overwrite."
  tmp=$(mktemp "$ROOT/.build.sh.XXXXXX")
  trap 'rm -f -- "$tmp"' EXIT
  cat > "$tmp" <<'RYZEN_PANEL'
#!/usr/bin/env bash
# RyZeN / Xiaomi Sweet — build and package inside Ubuntu ARM64 on Parallels with Rosetta.
set -uo pipefail
[[ $EUID -ne 0 ]] || { echo "Run as your Ubuntu user, not root/sudo."; exit 1; }
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
SRC="$ROOT/kernel_xiaomi_sweet"
TC="$ROOT/kernel_compiler/clang/clang-r596125/bin"
AK="$ROOT/AnyKernel3"
AK_URL=https://github.com/karthik558/AnyKernel3.git
AK_BRANCH=sweet
DEST="$ROOT/output"
DEFCONFIG=vendor/sweet_user_defconfig
LOG=$DEST/logs
OUT=out
SUFFIX=
BOOT=$SRC/$OUT/arch/arm64/boot
source "$SRC/scripts/sweet-variants.sh" || exit 1
# Detect online CPUs and usable RAM; reserve 2 GiB for Ubuntu and estimate 1.25 GiB/job.
resource_detect(){
  local mem_kb reserve_kb per_job_kb ram_jobs
  MAX_JOBS=$(getconf _NPROCESSORS_ONLN 2>/dev/null || nproc)
  (( MAX_JOBS > 0 )) || MAX_JOBS=1
  mem_kb=$(awk '/MemTotal:/{print $2}' /proc/meminfo)
  reserve_kb=$(( 2 * 1024 * 1024 ))
  per_job_kb=$(( 1280 * 1024 ))
  ram_jobs=$(( (mem_kb - reserve_kb) / per_job_kb ))
  (( ram_jobs < 1 )) && ram_jobs=1
  AUTO_JOBS=$(( ram_jobs < MAX_JOBS ? ram_jobs : MAX_JOBS ))
  # Keep a conservative ceiling on this 16-GiB Apple Silicon host.
  (( AUTO_JOBS > 8 )) && AUTO_JOBS=8
}
resource_detect
JOBS=$AUTO_JOBS
CCACHE_STATS_FILE='' 
# Local display and artifact timestamps; override with TZ=... when launching.
export TZ="${TZ:-Asia/Kolkata}"
# Fall back to a fixed IST offset if the timezone database is absent.
if [[ "$TZ" = Asia/Kolkata && ! -f /usr/share/zoneinfo/Asia/Kolkata ]]; then export TZ='IST-5:30'; fi
export ARCH=arm64 SUBARCH=arm64
export PATH="$TC:$PATH"
export CC='ccache clang'
export CCACHE_DIR="$ROOT/kernel_compiler/ccache"
export CCACHE_BASEDIR="$SRC"
mkdir -p "$LOG" "$CCACHE_DIR" || exit 1
KBUILD_COMPILER_STRING='Android Clang r596125 (not checked)'
# HOST* tools run on Ubuntu itself; target tools remain the original Android LLVM.
FLAGS=(O=out ARCH=arm64 LLVM=1 LLVM_IAS=1 AR=llvm-ar NM=llvm-nm LD=ld.lld OBJCOPY=llvm-objcopy OBJDUMP=llvm-objdump STRIP=llvm-strip READELF=llvm-readelf "CC=$CC" HOSTCC=/usr/bin/gcc HOSTCXX=/usr/bin/g++ HOSTLD=/usr/bin/ld HOSTAR=/usr/bin/ar)
# Never replace or switch an existing template silently.
ensure_anykernel(){
  local top remote branch
  if [[ ! -e "$AK" && ! -L "$AK" ]]; then
    git clone --branch "$AK_BRANCH" --single-branch "$AK_URL" "$AK" || return 1
  fi
  top=$(git -C "$AK" rev-parse --show-toplevel 2>/dev/null) || { echo "AnyKernel3 is not a Git checkout: $AK"; return 1; }
  [[ "$top" = "$(cd "$AK" && pwd -P)" ]] || { echo "AnyKernel3 is not a separate Git checkout"; return 1; }
  remote=$(git -C "$AK" remote get-url origin) || return 1
  branch=$(git -C "$AK" branch --show-current) || return 1
  case "${remote%.git}" in
    https://github.com/karthik558/AnyKernel3|git@github.com:karthik558/AnyKernel3|ssh://git@github.com/karthik558/AnyKernel3|ssh://git@ssh.github.com:443/karthik558/AnyKernel3|ssh://git@github.com:443/karthik558/AnyKernel3) ;;
    *) echo "Wrong AnyKernel3 origin: $remote. Expected $AK_URL. Existing files retained."; return 1;;
  esac
  [[ "$branch" = "$AK_BRANCH" ]] || { echo "AnyKernel3 must be on branch $AK_BRANCH (current: ${branch:-detached}). Existing files retained."; return 1; }
  [[ -f "$AK/anykernel.sh" ]] || { echo "Missing AnyKernel3 template: $AK/anykernel.sh"; return 1; }
  echo "AnyKernel3 ready: $AK_URL ($AK_BRANCH)"
}
# Check the release template before discarding a successful build. Use
# the same commit throughout the clean build, even if the checkout changes.
prepare_clean_package(){
  local tool
  ensure_anykernel || return 1
  for tool in tar gzip zip unzip cmp sha256sum; do
    command -v "$tool" >/dev/null || { echo "Missing packaging tool: $tool"; return 1; }
  done
  if ! GIT_TERMINAL_PROMPT=0 git -C "$AK" fetch --no-tags origin "refs/heads/$AK_BRANCH:refs/remotes/origin/$AK_BRANCH"; then
    echo "WARNING: Could not refresh AnyKernel3. Using the last fetched $AK_BRANCH revision." >&2
  fi
  clean_ak_rev=$(git -C "$AK" rev-parse --verify "refs/remotes/origin/$AK_BRANCH^{commit}") || return 1
  echo "Clean build uses AnyKernel3 origin/$AK_BRANCH at $clean_ak_rev (local edits excluded)"
  case "${RYZEN_PAYLOAD:-xz}" in
    gzip) return 0;;
    xz) ;;
    *) echo "RYZEN_PAYLOAD must be xz or gzip"; return 1;;
  esac
  (
    local probe
    probe=$(mktemp -d "$DEST/.xz-check.XXXXXX") || exit 1
    trap 'rm -rf -- "$probe"' EXIT
    git -C "$AK" archive "$clean_ak_rev" anykernel.sh tools/xz2gz | tar -x -C "$probe" || exit 1
    grep -q '^restore_kernel()' "$probe/anykernel.sh" || exit 1
    compress_kernel "$probe/anykernel.sh" | "$probe/tools/xz2gz" | gzip -dc | cmp - "$probe/anykernel.sh"
  ) || { echo "AnyKernel3 XZ preflight failed. Existing output preserved."; return 1; }
}
compress_kernel(){
  XZ_DEFAULTS= XZ_OPT= xz -T1 --check=crc32 --arm64 --lzma2=preset=8 -c "$1"
}
preflight(){
  local version host
  [[ "$(uname -m)" = aarch64 && "$(uname -s)" = Linux ]] || { echo "Run in the ARM64 Ubuntu VM, not macOS or an x86 shell."; return 1; }
  [[ -f "$SRC/Makefile" && -f "$SRC/arch/arm64/configs/$DEFCONFIG" ]] || { echo "Missing source or defconfig: $SRC"; return 1; }
  for tool in gcc g++ ld ar make ccache; do
    command -v "$tool" >/dev/null || { echo "Missing host tool: $tool. Run setup-kernel.sh."; return 1; }
  done
  host=$(/usr/bin/gcc -dumpmachine) || return 1
  [[ "$host" = aarch64* ]] || { echo "Expected native ARM64 GCC; got $host"; return 1; }
  printf '#include <sys/types.h>\nint main(void){return 0;}\n' | /usr/bin/gcc -x c -fsyntax-only - || { echo "Native development headers missing. Run setup-kernel.sh."; return 1; }
  [[ -x "$TC/clang" ]] || { echo "Compiler missing: $TC/clang"; return 1; }
  version=$("$TC/clang" --version 2>&1) || { printf '%s\n' "$version"; echo "Rosetta/toolchain check failed. Use option 12 if this is an AOT cache error, or run setup-kernel.sh for missing libraries."; return 1; }
  export KBUILD_COMPILER_STRING="$(printf '%s\n' "$version" | head -n 1 | sed -E 's/\(https?:[^)]*\)//g; s/[[:space:]]+$//')"
  printf '%s\n' "$KBUILD_COMPILER_STRING" "Native host compiler: $host"
  ccache --set-config=compression=true && ccache --set-config=max_size=10G || return 1
  return 0
}
runmake(){ (cd "$SRC" && make "${FLAGS[@]}" "$@"); }
invalidate(){ rm -f "$SRC/$OUT/.meraki-build-ok" "$SRC/$OUT/.ryzen-build-ok"; }
config(){ preflight && invalidate && sweet_configure; }
repair_rosetta(){
  local answer
  [[ -d /var/cache/prlrosettad ]] || { echo "No Parallels Rosetta AOT cache directory found."; return 1; }
  echo "Close other x86 Linux apps and stop all builds first. This removes only .aotcache files, not your source or compiler."
  read -r -p 'Clear Rosetta cache? Type RESET: ' answer || return 1
  [[ "$answer" = RESET ]] || return 1
  sudo find /var/cache/prlrosettad -maxdepth 1 -type f -name '*.aotcache' -delete || return 1
  "$TC/clang" --version
}
build(){
  local log
  log=$(mktemp "$LOG/build-$(date +%Y%m%d-%H%M%S)-XXXXXX.log") || return 1
  BUILD_LOG=$log
  invalidate || return 1
  if ! preflight > "$log" 2>&1; then cat "$log"; return 1; fi
  cat "$log"
  sweet_prepare_config 2>&1 | tee -a "$log" || return 1
  if time runmake -j"$JOBS" 2>&1 | tee -a "$log"; then
    sweet_config_matches "$SRC/$OUT/.config" || return 1
    touch "$SRC/$OUT/.ryzen-build-ok" || return 1
    echo "Build succeeded: $log"
  else echo "Build failed: $log"; return 1; fi
}
# Keep the flash ZIP compatible with ordinary recovery unzip. Only the
# kernel payload uses XZ. Exercise the actual ARM64 recovery binary here.
package_kernel(){
  local tree=$1 tmp=$2
  case "${RYZEN_PAYLOAD:-xz}" in
    gzip) cp "$BOOT/Image.gz" "$tree/" || return 1; return 0;;
    xz) ;;
    *) echo "RYZEN_PAYLOAD must be xz or gzip"; return 1;;
  esac
  [[ -x "$tree/tools/xz2gz" ]] && grep -q '^restore_kernel()' "$tree/anykernel.sh" ||
    { echo "Sweet AnyKernel3 XZ support missing. Update the template or use RYZEN_PAYLOAD=gzip."; return 1; }
  [[ ! -e "$tree/Image.gz" && ! -e "$tree/kernel.xz" && ! -e "$tree/Image.gz.part" ]] ||
    { echo "Remove stale kernel payloads from the AnyKernel3 template."; return 1; }

  echo "Compressing kernel with ARM64 XZ and verifying recovery conversion..."
  gzip -dc "$BOOT/Image.gz" > "$tmp/original" || return 1
  compress_kernel "$tmp/original" > "$tree/kernel.xz" || return 1
  "$tree/tools/xz2gz" < "$tree/kernel.xz" > "$tmp/Image.gz.part" || return 1
  gzip -dc "$tmp/Image.gz.part" | cmp - "$tmp/original" ||
    { echo "Recovery kernel round trip failed."; return 1; }
  (cd "$tmp" && sha256sum Image.gz.part) > "$tree/kernel.sha256" || return 1
}
# Critical packaging steps are checked explicitly, including when called with &&.
package_impl(){ (
  local zipname=$1 a tmp tree
  [[ -s "$BOOT/Image.gz" && -s "$BOOT/dtbo.img" ]] || { echo "Missing kernel artifacts"; exit 1; }
  if [[ ! -s "$SRC/$OUT/include/config/kernel.release" ]] || ! grep -qi 'RyZeN' "$SRC/$OUT/include/config/kernel.release"; then
    echo "WARNING: Existing compiled kernel release is not verified as RyZeN. Packaging does not rename the kernel binary."
    read -r -p "Package anyway? [y/N] " a || exit 1
    [[ "$a" = y || "$a" = Y ]] || exit 1
  fi
  if [[ ! -f "$SRC/$OUT/.ryzen-build-ok" ]]; then
    read -r -p "Package existing artifacts from a known successful build? [y/N] " a || exit 1
    [[ "$a" = y || "$a" = Y ]] || exit 1
  fi
  ensure_anykernel || exit 1
  [[ ! -e "$zipname" ]] || { echo "ZIP already exists: $zipname"; exit 1; }
  tmp=$(mktemp -d "$DEST/.package.XXXXXX") || exit 1
  trap 'rm -rf -- "$tmp"' EXIT
  sweet_verify_image "$tmp/image.config" || exit 1
  tree="$tmp/tree"
  mkdir "$tree" || exit 1
  if [[ -n "${clean_ak_rev:-}" ]]; then
    echo "Packaging AnyKernel3 $clean_ak_rev"
    git -C "$AK" archive "$clean_ak_rev" | tar -x -C "$tree" || exit 1
  else
    cp -a "$AK/." "$tree/" || exit 1
    rm -rf -- "$tree/.git" || exit 1
  fi
  package_kernel "$tree" "$tmp" || exit 1
  cp "$BOOT/dtbo.img" "$tree/" || exit 1
  find "$BOOT/dts" -name '*.dtb' -exec cat {} + > "$tree/dtb" || exit 1
  [[ -s "$tree/dtb" ]] || { echo "Missing DTBs"; exit 1; }
  sed -i -e 's/is_slot_device=0/is_slot_device=auto/g' \
    -e "s/^kernel\.string=.*/kernel.string=RyZeN$SUFFIX by KARTHIK LAL/" "$tree/anykernel.sh" || exit 1
  grep -qxF "kernel.string=RyZeN$SUFFIX by KARTHIK LAL" "$tree/anykernel.sh" || { echo "AnyKernel3 branding field missing"; exit 1; }
  (cd "$tree" && zip -qr9 "$tmp/package.zip" . -x '.git*' 'README.md' '*placeholder') || exit 1
  unzip -tq "$tmp/package.zip" || exit 1
  mv -n -- "$tmp/package.zip" "$zipname" || exit 1
  [[ ! -e "$tmp/package.zip" && -s "$zipname" ]] || { echo "ZIP was not saved; target may already exist."; exit 1; }
  echo "Saved: $zipname"
  stat -c %s "$zipname" | awk '{printf "ZIP size %.2f MiB\n", $1/1048576}'
); }
duration(){
  local t=$1
  (( t >= 0 )) || t=0
  printf '%02dh %02dm %02ds' "$((t/3600))" "$((t%3600/60))" "$((t%60))"
}
timed_build(){
  local tick=$SECONDS rc=0
  build || rc=$?
  BUILD_SECONDS=$((SECONDS-tick))
  return "$rc"
}
timed_package(){
  local tick=$SECONDS rc=0 target
  local label=
  [[ "${RYZEN_PAYLOAD:-xz}" != xz ]] || label=XZ-
  target="$DEST/RyZeN-Sweet$SUFFIX-$(date +%Y%m%d-%H%M%S).zip"
  local package_log
  package_log=$(mktemp "$LOG/package-$(date +%Y%m%d-%H%M%S)-XXXXXX.log") || return 1
  PACKAGE_LOG=$package_log
  package_impl "$target" 2>&1 | tee "$package_log" || rc=$?
  PACKAGE_SECONDS=$((SECONDS-tick))
  if (( rc == 0 )); then PACKAGE_FILE=$target; fi
  return "$rc"
}
clean_and_build(){
  local clean_ak_rev
  preflight && prepare_clean_package && rm -rf -- "$SRC/$OUT" && timed_build && timed_package
}
build_and_package(){ ensure_anykernel && timed_build && timed_package; }
# Telegram is opt-in. Credentials stay outside the kernel repository and scripts.
TG_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/ryzen/telegram.conf"
TG_DEFAULT_CHAT='-1002529827551'
TG_DEFAULT_TOPIC='34881'
tg_valid(){
  [[ "$1" =~ ^[0-9]+:[A-Za-z0-9_-]+$ && "$2" =~ ^(-?[0-9]+|@[A-Za-z0-9_]+)$ && ( -z "$3" || "$3" =~ ^[1-9][0-9]*$ ) ]]
}
tg_load(){
  local -a fields=()
  [[ -f "$TG_CONFIG" && ! -L "$TG_CONFIG" && -O "$TG_CONFIG" ]] || return 1
  [[ "$(stat -c '%a' "$TG_CONFIG" 2>/dev/null)" =~ ^(600|400)$ ]] || { echo "Telegram config must be private (chmod 600)."; return 1; }
  mapfile -t fields < "$TG_CONFIG" || return 1
  (( ${#fields[@]} == 3 )) || return 1
  tg_valid "${fields[0]}" "${fields[1]}" "${fields[2]}" || return 1
  TG_BOT="${fields[0]}"; TG_CHAT="${fields[1]}"; TG_TOPIC="${fields[2]}"
}
tg_request(){
  local method=$1 timeout=$2 result
  shift 2
  command -v curl >/dev/null && command -v python3 >/dev/null || { echo "Telegram requires curl and python3."; return 1; }
  # Feed the secret-bearing URL to curl over stdin; do not expose it as an argument or in logs.
  result=$(printf 'url = "https://api.telegram.org/bot%s/%s"\n' "$TG_BOT" "$method" |
    curl -q --config - --silent --fail --connect-timeout 8 --max-time "$timeout" --request POST "$@" 2>/dev/null) || {
      echo "Telegram $method failed (network, permissions, API or timeout). Local files retained."
      return 1
    }
  if ! printf '%s' "$result" | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin).get("ok") is True else 1)' 2>/dev/null; then
    echo "Telegram $method was not accepted. Local files retained."
    return 1
  fi

  # Automatically pin the uploaded kernel ZIP.
  if [[ "$method" == "sendDocument" ]]; then
    local message_id
    message_id=$(printf '%s' "$result" | python3 -c '
import json, sys
r = json.load(sys.stdin).get("result", {})
if r.get("document", {}).get("file_name", "").lower().endswith(".zip"):
    print(r.get("message_id", ""))
' 2>/dev/null)

    if [[ "$message_id" =~ ^[1-9][0-9]*$ ]]; then
      if tg_request pinChatMessage 12 \
        --data-urlencode "chat_id=$TG_CHAT" \
        --data-urlencode "message_id=$message_id" \
        --data-urlencode "disable_notification=true"; then
        echo "Telegram: Kernel ZIP pinned successfully."
      else
        echo "Telegram: ZIP uploaded, but pinning failed."
      fi
    fi
  fi

}
tg_escape(){ printf '%s' "$1" | sed -e 's/\&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
tg_message(){
  local -a args=(--data-urlencode "chat_id=$TG_CHAT" --data-urlencode "parse_mode=HTML" --data-urlencode "text=$1")
  [[ -z "$TG_TOPIC" ]] || args+=(--data-urlencode "message_thread_id=$TG_TOPIC")
  tg_request sendMessage 12 "${args[@]}"
}
tg_document(){
  local file=$1 caption=$2 size
  [[ -s "$file" ]] || return 0
  size=$(stat -c '%s' "$file") || return 1
  if (( size > 50000000 )); then
    echo "Telegram upload skipped: ${file##*/} exceeds the Bot API 50 MB limit."
    tg_message "<b>Upload notice:</b> File too large for Telegram: <code>$(tg_escape "${file##*/}")</code>. Saved locally." || true
    return 1
  fi
  local -a args=(--form-string "chat_id=$TG_CHAT" --form-string "caption=$caption" --form "document=@\"$file\"")
  [[ -z "$TG_TOPIC" ]] || args+=(--form-string "message_thread_id=$TG_TOPIC")
  printf 'Telegram: uploading %s...\n' "${file##*/}"
  tg_request sendDocument 240 "${args[@]}"
}
tg_configure(){
  local token chat topic answer tmp
  echo "Build start and finish notices go to the selected Telegram chat/topic. Successful ZIPs are uploaded and pinned."
  echo "Build logs stay local. The bot needs permission to send files and pin messages."
  read -r -s -p 'Bot token (from BotFather; hidden): ' token || return 1
  printf '\n'
  read -r -p "Chat ID [$TG_DEFAULT_CHAT]: " chat || return 1
  read -r -p "Topic ID [$TG_DEFAULT_TOPIC] (type none for main chat): " topic || return 1
  chat=${chat:-$TG_DEFAULT_CHAT}; topic=${topic:-$TG_DEFAULT_TOPIC}
  [[ "$topic" != none ]] || topic=''
  tg_valid "$token" "$chat" "$topic" || { echo "Invalid token, chat ID or topic ID."; return 1; }
  printf 'Destination: %s | topic: %s\n' "$chat" "${topic:-main chat}"
  read -r -p 'Enable automatic uploads to this destination? Type ENABLE: ' answer || return 1
  [[ "$answer" = ENABLE ]] || return 1
  (umask 077; mkdir -p -- "$(dirname -- "$TG_CONFIG")") || return 1
  tmp=$(mktemp "${TG_CONFIG}.XXXXXX") || return 1
  if ! (umask 077; printf '%s\n%s\n%s\n' "$token" "$chat" "$topic" > "$tmp") || ! chmod 600 "$tmp" || ! mv -fT -- "$tmp" "$TG_CONFIG"; then
    rm -f -- "$tmp"; echo "Could not save Telegram configuration."; return 1
  fi
  echo "Telegram configuration saved (private, outside the workspace)."
  if tg_load && tg_message '<b>RyZeN | Notifications connected</b>
Xiaomi Sweet · KARTHIK LAL'; then
    echo "Telegram test message sent."
  else echo "Settings saved, but test failed. Check your bot access and topic."; fi
}
tg_menu(){
  local a
  while true; do
    printf '\n=== RyZeN TELEGRAM NOTIFICATIONS ===\n'
    if tg_load; then printf 'Enabled | Chat: %s | Topic: %s\n' "$TG_CHAT" "${TG_TOPIC:-main}"; else echo 'Not configured / disabled'; fi
    printf '%s\n' '01 Configure / enable Telegram' '02 Send test message' '03 Disable notifications (remove saved credentials)' '00 Back'
    read -r -p 'Select: ' a || return 0
    case "$a" in
      1|01) tg_configure;;
      2|02) if tg_load; then tg_message '<b>RyZeN | Telegram test</b>' && echo "Test message sent."; else echo "Configure Telegram first."; fi;;
      3|03) read -r -p 'Remove stored Telegram credentials? Type DISABLE: ' a || return 0; if [[ "$a" = DISABLE ]]; then rm -f -- "$TG_CONFIG"; unset TG_BOT TG_CHAT TG_TOPIC; echo "Telegram disabled."; fi;;
      0|00) return 0;;
      *) echo "Invalid choice";;
    esac
  done
}
tg_start(){
  local action=$1 branch commit
  branch=$(git -C "$SRC" rev-parse --abbrev-ref HEAD 2>/dev/null || printf 'unknown')
  commit=$(git -C "$SRC" rev-parse --short HEAD 2>/dev/null || printf 'unknown')
  tg_message "$(printf '<b>RyZeN | OPERATION STARTED</b>\n\n<b>Device:</b> Xiaomi Sweet (ARM64)\n<b>Action:</b> %s\n<b>Branch:</b> <code>%s</code>\n<b>Commit:</b> <code>%s</code>\n<b>Jobs:</b> %s\n<b>Started:</b> %s\n\n<i>KARTHIK LAL · Ubuntu / Rosetta</i>' "$(tg_escape "$action")" "$(tg_escape "$branch")" "$(tg_escape "$commit")" "$JOBS" "$(date '+%Y-%m-%d %H:%M:%S %Z')")"
}
tg_finish(){
  local rc=$1 action=$2 branch=$3 commit=$4 release=$5 started=$6 finished=$7 elapsed=$8 report=$9
  local headline msg times='' size=''
  if (( rc == 0 )); then headline='✓ RyZeN | SUCCESS'; else headline="✕ RyZeN | FAILED / CANCELLED (exit $rc)"; fi
  [[ -z "$BUILD_SECONDS" ]] || times+=$'\n'"<b>Build:</b> $(duration "$BUILD_SECONDS")"
  [[ -z "$PACKAGE_SECONDS" ]] || times+=$'\n'"<b>Packaging:</b> $(duration "$PACKAGE_SECONDS")"
  if (( rc == 0 )) && [[ -n "$PACKAGE_FILE" && -s "$PACKAGE_FILE" ]]; then
    size=$(du -h "$PACKAGE_FILE" | cut -f1)
    times+=$'\n'"<b>Artifact:</b> <code>$(tg_escape "${PACKAGE_FILE##*/}")</code>"$'\n'"<b>ZIP size:</b> $(tg_escape "$size") · Integrity verified"
  fi
  msg=$(printf '<b>%s</b>\n\n<b>Device:</b> Xiaomi Sweet (ARM64)\n<b>Action:</b> %s\n<b>Branch / commit:</b> <code>%s / %s</code>\n<b>Kernel release:</b> <code>%s</code>\n<b>Compiler:</b> %s\n<b>Jobs:</b> %s\n\n<b>Started:</b> %s\n<b>Finished:</b> %s\n<b>Total time:</b> %s%s\n\n<i>RyZeN by KARTHIK LAL</i>' "$headline" "$(tg_escape "$action")" "$(tg_escape "$branch")" "$(tg_escape "$commit")" "$(tg_escape "$release")" "$(tg_escape "$KBUILD_COMPILER_STRING")" "$JOBS" "$(tg_escape "$started")" "$(tg_escape "$finished")" "$(duration "$elapsed")" "$times")
  tg_message "$msg" || true
  # Upload only the ZIP generated by this successful operation, never a stale package.
  if (( rc == 0 )) && [[ -n "$PACKAGE_FILE" ]]; then
    tg_document "$PACKAGE_FILE" 'RyZeN | Flashable kernel ZIP' || true
  fi
}

run_operation(){
  local action=$1; shift
  local started finished tick elapsed rc=0 status color report summary branch commit release bytes tg_active=0
  BUILD_LOG=''; PACKAGE_LOG=''; PACKAGE_FILE=''; BUILD_SECONDS=''; PACKAGE_SECONDS=''
  CCACHE_STATS_FILE=$(mktemp "$LOG/ccache-$(date +%Y%m%d-%H%M%S)-XXXXXX.log") || return 1
  export CCACHE_STATSLOG="$CCACHE_STATS_FILE"
  if [[ "$action" != "Generate defconfig" ]] && tg_load; then
    tg_active=1
    tg_start "$action" || true
  fi
  started=$(date '+%Y-%m-%d %H:%M:%S %Z (%z)')
  tick=$SECONDS
  "$@" || rc=$?
  elapsed=$((SECONDS-tick))
  finished=$(date '+%Y-%m-%d %H:%M:%S %Z (%z)')
  if (( rc == 0 )); then status=SUCCESS; color=$'\033[1;32m'; else status="FAILED / CANCELLED (exit $rc)"; color=$'\033[1;31m'; fi
  branch=$(git -c safe.directory="$SRC" -C "$SRC" rev-parse --abbrev-ref HEAD 2>/dev/null || printf 'unknown')
  commit=$(git -c safe.directory="$SRC" -C "$SRC" rev-parse --short HEAD 2>/dev/null || printf 'unknown')
  release=$(cat "$SRC/$OUT/include/config/kernel.release" 2>/dev/null || printf 'not available')
  report=$(mktemp "$LOG/summary-$(date +%Y%m%d-%H%M%S)-XXXXXX.txt") || report=''
  summary=$(
    printf '%s\n' '============================================================' '                 RyZeN KERNEL BUILD SUMMARY' '============================================================'
    printf '%-19s : %s\n' 'Status' "$status" 'Action' "$action" 'Developer label' 'KARTHIK LAL' 'Device' 'Xiaomi Sweet (ARM64)' 'Branch / commit' "$branch / $commit" 'Kernel release' "$release" 'Defconfig' 'vendor/sweet_user_defconfig' 'Compiler' "$KBUILD_COMPILER_STRING" 'Host compiler' '/usr/bin/gcc (native ARM64)' 'Build jobs' "$JOBS" 'Detected CPUs' "$MAX_JOBS" 'Detected RAM' "$(awk '/MemTotal:/{printf "%.1f GiB", $2/1048576}' /proc/meminfo)" 'Auto job recommendation' "$AUTO_JOBS" 'CCACHE stats log' "$CCACHE_STATS_FILE" 'Started' "$started" 'Finished' "$finished" 'Total elapsed' "$(duration "$elapsed")"
    if [[ -n "$BUILD_SECONDS" ]]; then printf '%-19s : %s\n' 'Build duration' "$(duration "$BUILD_SECONDS")"; fi
    if [[ -n "$PACKAGE_SECONDS" ]]; then printf '%-19s : %s\n' 'Packaging duration' "$(duration "$PACKAGE_SECONDS")"; fi
    printf '%-19s : %s\n' 'Kernel output' "$BOOT"
    if [[ -n "$PACKAGE_FILE" ]]; then
      bytes=$(stat -c '%s' "$PACKAGE_FILE" 2>/dev/null || printf 'unknown')
      printf '%-19s : %s\n' 'ZIP package' "${PACKAGE_FILE##*/}" 'ZIP size (bytes)' "$bytes" 'ZIP location' "$PACKAGE_FILE" 'ZIP integrity' 'PASSED'
    fi
    if [[ -n "$PACKAGE_LOG" ]]; then printf '%-19s : %s\n' 'Packaging log' "$PACKAGE_LOG"; fi
    if [[ -n "$BUILD_LOG" ]]; then printf '%-19s : %s\n' 'Build log' "$BUILD_LOG"; fi
    if [[ -n "$report" ]]; then printf '%-19s : %s\n' 'Summary report' "$report"; fi
    printf '%s\n' '============================================================'
  )
  # Color is terminal-only; log and report are readable plain text.
  printf '\n%s%s\033[0m\n' "$color" "$summary"
  if [[ -n "$report" ]]; then printf '%s\n' "$summary" > "$report" || echo "WARNING: Cannot save summary report" >&2; fi
  if [[ -n "$BUILD_LOG" ]]; then printf '\n%s\n' "$summary" >> "$BUILD_LOG" || echo "WARNING: Cannot append summary to build log" >&2; fi
  if [[ -n "$CCACHE_STATS_FILE" && -f "$CCACHE_STATS_FILE" ]]; then
    local stats_text
    stats_text=$(CCACHE_STATSLOG="$CCACHE_STATS_FILE" ccache --show-log-stats --verbose 2>&1 || true)
    printf '\n%s\n%s\n' '---------------- CCACHE PER-OPERATION STATISTICS ----------------' "$stats_text"
    [[ -z "$report" ]] || printf '\n%s\n%s\n' '---------------- CCACHE PER-OPERATION STATISTICS ----------------' "$stats_text" >> "$report"
    [[ -z "$BUILD_LOG" ]] || printf '\n%s\n%s\n' '---------------- CCACHE PER-OPERATION STATISTICS ----------------' "$stats_text" >> "$BUILD_LOG"
  fi
  unset CCACHE_STATSLOG
  if (( tg_active )); then
    tg_finish "$rc" "$action" "$branch" "$commit" "$release" "$started" "$finished" "$elapsed" "$report" || true
  fi
  unset TG_BOT TG_CHAT TG_TOPIC
  return "$rc"
}
# Git actions are deliberately separate from builds. No implicit merge, rebase or push.
kgit(){ git -C "$SRC" "$@"; }
git_clean(){
  local changes
  changes=$(kgit status --porcelain) || return 1
  [[ -z "$changes" ]] || { echo "Working tree is not clean. Commit or stash your changes manually first."; return 1; }
}
git_switch(){
  local mode=$1 branch previous
  git_clean || return 1
  kgit branch --list
  read -r -p "Branch name: " branch || return 1
  [[ -n "$branch" && "$branch" != -* ]] || return 1
  kgit check-ref-format --branch "$branch" >/dev/null || return 1
  previous=$(kgit rev-parse HEAD) || return 1
  if [[ "$mode" = create ]]; then kgit switch -c "$branch" || return 1
  else
    kgit show-ref --verify --quiet "refs/heads/$branch" || { echo "Local branch does not exist."; return 1; }
    kgit switch --no-guess "$branch" || return 1
  fi
  if [[ "$(kgit rev-parse HEAD)" != "$previous" ]]; then
    invalidate || return 1
    ( OUT=out-ksu; invalidate ) || return 1
    echo "Different commit checked out. Use clean build (02) before packaging; CCACHE remains intact."
  fi
}
git_push(){
  local branch remote a
  branch=$(kgit branch --show-current) || return 1
  [[ -n "$branch" ]] || { echo "Detached HEAD. Switch to a named branch first."; return 1; }
  remote=$(kgit remote get-url --push --all origin) || return 1
  case "${remote%.git}" in
    git@github.com:karthik558/SM7150-4.14-RyZeN|https://github.com/karthik558/SM7150-4.14-RyZeN|ssh://git@github.com/karthik558/SM7150-4.14-RyZeN|ssh://git@ssh.github.com:443/karthik558/SM7150-4.14-RyZeN|ssh://git@github.com:443/karthik558/SM7150-4.14-RyZeN) ;;
    *) echo "Refusing push: origin push URL does not match your RyZeN repository: $remote"; return 1;;
  esac
  kgit status --short --branch
  echo "Push committed history only: $branch -> $remote"
  read -r -p "Type PUSH to proceed (no force push): " a || return 1
  [[ "$a" = PUSH ]] || return 1
  kgit push -u origin "refs/heads/$branch:refs/heads/$branch"
}
# Upstream is optional on fresh clones of the private RyZeN repository.
git_upstream_ready(){
  kgit remote get-url upstream >/dev/null 2>&1 || {
    echo "No upstream remote configured. Your origin is the RyZeN repository; upstream is optional."
    return 1
  }
  if [[ "${1:-remote}" = ref ]]; then
    kgit show-ref --verify --quiet refs/remotes/upstream/17.0 || {
      echo "No fetched upstream/17.0 reference. Use Git option 07 first."
      return 1
    }
  fi
}
git_panel(){
  local choice
  [[ "$(kgit rev-parse --is-inside-work-tree 2>/dev/null)" = true ]] || { echo "Kernel Git checkout not found."; return 1; }
  while true; do
    printf '\n=== RyZeN GIT MANAGEMENT | %s ===\n' "$(kgit branch --show-current)"
    printf '%s\n' '01 Status' '02 Recent commits' '03 Remotes' '04 List branches' '05 Create and switch branch' '06 Switch existing local branch' '07 Fetch upstream' '08 Compare upstream/17.0 with HEAD' '09 Show defconfig differences vs upstream' '10 Verify HEAD signature' '11 Push current branch to my origin (confirmation)' '12 Fetch origin' '00 Back to build panel'
    read -r -p 'Git select: ' choice || return 0
    case "$choice" in
      1|01) kgit status --short --branch;;
      2|02) kgit --no-pager log -20 --oneline --decorate;;
      3|03) kgit remote -v;;
      4|04) kgit --no-pager branch -avv;;
      5|05) git_switch create;;
      6|06) git_switch existing;;
      7|07) git_upstream_ready && kgit fetch upstream;;
      8|08) git_upstream_ready ref && { echo 'Left = upstream-only; right = local-only (last fetched refs)'; kgit rev-list --left-right --count upstream/17.0...HEAD && kgit --no-pager log --oneline --left-right upstream/17.0...HEAD; };;
      9|09) git_upstream_ready ref && kgit --no-pager diff upstream/17.0 -- "arch/arm64/configs/$DEFCONFIG";;
      10) kgit verify-commit HEAD;;
      11) git_push;;
      12) kgit fetch origin;;
      0|00) return 0;;
      *) echo 'Invalid choice';;
    esac
    read -r -p 'Press Enter to continue...' _ || return 0
  done
}
while true; do
  printf '\n=== RyZeN KERNEL DEVELOPMENT PANEL | SWEET | Ubuntu/Rosetta | Jobs: %s ===\n' "$JOBS"
  printf '%s\n' '01 Incremental build + ZIP' '02 Clean build + ZIP (confirmation)' '03 Package existing kernel' '04 Build and package' '05 Generate defconfig' '06 Cache stats' '07 Latest log' '08 Resources' '09 Set jobs' '10 Clone AnyKernel3' '11 Git status' '12 Repair Rosetta AOT cache' '13 Check toolchain' '14 Show detected CPU/RAM recommendation' '15 Git management' '16 Telegram notifications' '17 KernelSU Next incremental build + ZIP' '18 KernelSU Next clean build + ZIP (confirmation)' '19 Both variants + ZIPs (incremental)' '00 Exit'
  read -r -p 'Select: ' n || exit 0
  case "$n" in
    1|01) run_operation "Incremental kernel build + ZIP" build_and_package;;
    2|02) read -r -p 'Delete out and rebuild? Type CLEAN: ' a; [[ "$a" != CLEAN ]] || run_operation "Clean kernel build + ZIP" clean_and_build;;
    3|03) run_operation "Package existing kernel" timed_package;;
    4|04) run_operation "Build and package kernel" build_and_package;;
    5|05) run_operation "Generate defconfig" config;;
    6|06) ccache --show-stats;;
    7|07) log=$(find "$LOG" -maxdepth 1 -name 'build-*.log' | sort | tail -1); if [[ -n "$log" ]]; then tail -100 "$log"; else echo "No panel logs yet"; fi;;
    8|08) uname -m; printf 'Detected CPUs: %s | RAM-based auto jobs: %s | Current jobs: %s\n' "$MAX_JOBS" "$AUTO_JOBS" "$JOBS"; free -h; df -h "$ROOT" "$DEST"; du -sh "$SRC/out" "$SRC/out-ksu" "$CCACHE_DIR" 2>/dev/null;;
    9|09) read -r -p "Jobs (1-$MAX_JOBS; auto recommendation $AUTO_JOBS): " j; if [[ "$j" =~ ^[1-9][0-9]{0,2}$ ]] && (( j <= MAX_JOBS )); then JOBS=$j; else echo "Invalid jobs"; fi;;
    10) ensure_anykernel;;
    11) git -c safe.directory="$SRC" -C "$SRC" status --short --branch;;
    12) repair_rosetta;;
    13) preflight;;
    14) printf 'Online CPUs: %s\nAutomatic RAM-aware jobs: %s\nCurrent jobs: %s\n' "$MAX_JOBS" "$AUTO_JOBS" "$JOBS"; free -h;;
    15) git_panel;;
    16) tg_menu;;
    17) sweet_ksu_build incremental;;
    18) read -r -p 'Delete out-ksu and rebuild? Type CLEAN: ' a; [[ "$a" != CLEAN ]] || sweet_ksu_build clean;;
    19) sweet_both_builds;;
    0|00) exit 0;;
    *) echo 'Invalid choice';;
  esac
  read -r -p 'Press Enter to continue...' _ || exit 0
done
RYZEN_PANEL
  bash -n "$tmp"
  chmod 755 "$tmp"
  if [[ -e "$ROOT/build.sh" ]]; then
    backup=$(mktemp "$ROOT/build.sh.backup-$(date +%Y%m%d-%H%M%S)-XXXXXX")
    cp -p -- "$ROOT/build.sh" "$backup"
    echo "Backup: $backup"
  fi
  mv -- "$tmp" "$ROOT/build.sh"
  echo "Installed: $ROOT/build.sh"
else
  echo "Existing build.sh left unchanged."
fi
say "Setup complete"
printf '%s\n' "Launch: cd \"$ROOT\" && ./build.sh" "Output: $ROOT/output" "Remote IDE source: $SRC"
echo "Standard builds use 01/02 (out), KernelSU Next uses 17/18 (out-ksu), and 19 builds both incrementally."
echo "XZ packaging is the default. Use option 16 to configure or test Telegram notifications."
echo "Current VM addresses: $(hostname -I)"
echo "SSH from Mac: ssh $(id -un)@<VM-IPv4>"
echo "No build was started, no existing repositories were reset, and no SSH passwords or keys were replaced."
