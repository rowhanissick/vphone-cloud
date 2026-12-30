#!/usr/bin/env bash
# kaggle/build-emulator.sh - Phase 2: build reims-vgpu and QEMU from the forks on Kaggle's Ubuntu.
#
# Based on vphone-linux/build.sh and setup/setup.sh, but it:
#   - installs the packages and Rust itself (Kaggle image is a bare Ubuntu container);
#   - clones the forks at the pinned commits in kaggle/forks.lock (the tarball has no submodules);
#   - keeps all sources and build files in scratch ($WORK), because /kaggle/working is 20 GB;
#   - writes a small install tree to $OUT, which you can save as a private Kaggle Dataset.
#
# Paths (override with env):
#   REPO=/kaggle/working/vphone-cloud      this checkout (read only; copied to $WORK/src)
#   WORK=/kaggle/tmp/vphone-build          scratch: sources, cargo target, qemu build (not saved)
#   OUT=/kaggle/working/vphone-build-out   saved output: qemu-install tree
#   FORCE=1                                rebuild even if the output already exists
#
# Safe to re-run. Needs root (sudo is used when not root) and about 25 GB free in $WORK.
set -Eeuo pipefail

REPO=${REPO:-/kaggle/working/vphone-cloud}
if [ -d /kaggle/tmp ] && [ -w /kaggle/tmp ]; then SCRATCH_BASE=/kaggle/tmp; else SCRATCH_BASE=/tmp; fi
WORK=${WORK:-$SCRATCH_BASE/vphone-build}
OUT=${OUT:-/kaggle/working/vphone-build-out}
FORCE=${FORCE:-0}
QEMU_BIN_REL="qemu-install/opt/vphone/bin/qemu-system-aarch64"

log()  { printf '\n[build-emulator] %s\n' "$*"; }
warn() { printf '[build-emulator] WARN: %s\n' "$*" >&2; }
die()  { printf '\n[build-emulator] ERROR: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
SUDO=""; [ "$(id -u)" = 0 ] || SUDO=sudo

free_gb() { df -BG --output=avail "$1" 2>/dev/null | tail -1 | tr -dc '0-9'; }

[ -d "$REPO/kaggle" ] || die "repo not found at $REPO (run the download cell first, or set REPO=...)"
[ -f "$REPO/kaggle/forks.lock" ] || die "missing $REPO/kaggle/forks.lock"
have apt-get || die "apt-get missing: this script expects a Debian/Ubuntu image"

if [ "$FORCE" != 1 ] && [ -x "$OUT/$QEMU_BIN_REL" ]; then
  log "Already built: $OUT/$QEMU_BIN_REL (set FORCE=1 to rebuild)"
  exit 0
fi

mkdir -p "$WORK" "$OUT"
avail=$(free_gb "$WORK"); avail=${avail:-0}
[ "$avail" -ge 25 ] || die "only $avail GB free on $WORK; the build needs about 25 GB"
log "Work dir $WORK ($avail GB free), output $OUT"

# ---------------------------------------------------------------- packages ---
log "Installing system packages (apt)"
$SUDO apt-get update -qq
WANT_PKGS=(git ca-certificates curl unzip xz-utils zstd bzip2 python3 python3-pip pkg-config
  gcc g++ make cmake ninja-build meson binutils clang lld
  libglib2.0-dev libpixman-1-dev libslirp-dev libssh-dev libzstd-dev nettle-dev libgmp-dev libgnutls28-dev
  libsdl2-dev libbz2-dev libx11-dev libxss-dev libxkbcommon-dev libwayland-dev wayland-protocols
  libxext-dev libxrandr-dev libxcursor-dev libxi-dev libxfixes-dev libxtst-dev libdrm-dev libdecor-0-dev
  libudev-dev flex bison dtc libssl-dev
  libvulkan-dev vulkan-tools)
PKGS=(); MISSING=()
for p in "${WANT_PKGS[@]}"; do
  if [ -n "$(apt-cache madison "$p" 2>/dev/null)" ]; then PKGS+=("$p"); else MISSING+=("$p"); fi
done
if [ "${#MISSING[@]}" -gt 0 ]; then warn "not in this Ubuntu release, skipped: ${MISSING[*]}"; fi
DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y -qq --no-install-recommends "${PKGS[@]}" >/dev/null

# QEMU wants a newer meson than older Ubuntu ships; pip's copy goes first in PATH.
if python3 -m pip --version >/dev/null 2>&1; then
  python3 -m pip install -q --upgrade --break-system-packages 'meson>=1.5' ninja 2>/dev/null ||
    python3 -m pip install -q --upgrade 'meson>=1.5' ninja 2>/dev/null ||
    warn "could not upgrade meson/ninja with pip; using the system copies"
fi
log "meson $(meson --version 2>/dev/null || echo missing), ninja $(ninja --version 2>/dev/null || echo missing)"

# lzfse: package if the release has it, else build the pinned commit (as build/build.sh does).
LZFSE_CFLAGS=(); LZFSE_LDFLAGS=()
if dpkg -s liblzfse-dev >/dev/null 2>&1 || [ -e /usr/include/lzfse.h ]; then
  log "lzfse: from the system package"
else
  log "lzfse: building from source (liblzfse-dev is not installed)"
  LZFSE_PREFIX="$WORK/lzfse-prefix"
  if [ ! -f "$LZFSE_PREFIX/lib/liblzfse.a" ]; then
    rm -rf "$WORK/lzfse" "$WORK/lzfse-build"
    git clone -q https://github.com/lzfse/lzfse.git "$WORK/lzfse"
    git -C "$WORK/lzfse" checkout -q e634ca58b4821d9f3d560cdc6df5dec02ffc93fd
    cmake -S "$WORK/lzfse" -B "$WORK/lzfse-build" -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
      -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DCMAKE_INSTALL_PREFIX="$LZFSE_PREFIX" >/dev/null
    cmake --build "$WORK/lzfse-build" -j"$(nproc)" >/dev/null
    cmake --install "$WORK/lzfse-build" >/dev/null
  fi
  [ -f "$LZFSE_PREFIX/lib/liblzfse.a" ] || die "lzfse build produced no liblzfse.a"
  LZFSE_CFLAGS=(--extra-cflags="-I$LZFSE_PREFIX/include")
  LZFSE_LDFLAGS=(--extra-ldflags="-L$LZFSE_PREFIX/lib")
fi

# nettle: QEMU needs >= 3.10; Ubuntu 24.04 ships 3.9.x, so build a static copy there.
NETTLE_CFLAGS=(); NETTLE_LDFLAGS=(); NETTLE_PKGCONFIG=""
sys_nettle=$(pkg-config --modversion nettle 2>/dev/null || echo 0)
if [ "$(printf '%s\n3.10\n' "$sys_nettle" | sort -V | head -1)" = "3.10" ]; then
  log "nettle: system $sys_nettle is new enough"
else
  log "nettle: system $sys_nettle is older than 3.10; building 3.10.1 (static)"
  NETTLE_PREFIX="$WORK/nettle-prefix"
  if [ ! -f "$NETTLE_PREFIX/lib/libnettle.a" ]; then
    rm -rf "$WORK/nettle-src"
    mkdir -p "$WORK/nettle-src"
    curl -fsSL --retry 5 --retry-all-errors --connect-timeout 20 -o "$WORK/nettle.tar.gz" \
      https://ftp.gnu.org/gnu/nettle/nettle-3.10.1.tar.gz || die "cannot download nettle 3.10.1"
    tar -C "$WORK/nettle-src" -xzf "$WORK/nettle.tar.gz" --strip-components=1
    ( cd "$WORK/nettle-src" && \
      ./configure --prefix="$NETTLE_PREFIX" --libdir="$NETTLE_PREFIX/lib" \
        --disable-shared --enable-static --disable-openssl >/dev/null && \
      make -j"$(nproc)" >/dev/null && make install >/dev/null ) || die "nettle 3.10.1 build failed"
  fi
  NETTLE_LIB=$(find "$NETTLE_PREFIX" -name libnettle.a 2>/dev/null | head -1)
  [ -n "$NETTLE_LIB" ] || die "nettle build produced no libnettle.a under $NETTLE_PREFIX"
  NETTLE_LIBDIR=$(dirname "$NETTLE_LIB")
  NETTLE_PKGCONFIG=$(find "$NETTLE_PREFIX" -name nettle.pc 2>/dev/null | head -1)
  [ -n "$NETTLE_PKGCONFIG" ] || die "nettle build produced no nettle.pc under $NETTLE_PREFIX"
  NETTLE_PKGCONFIG=$(dirname "$NETTLE_PKGCONFIG")
  log "nettle: libnettle.a in $NETTLE_LIBDIR, pkgconfig in $NETTLE_PKGCONFIG"
  NETTLE_CFLAGS=(--extra-cflags="-I$NETTLE_PREFIX/include")
  NETTLE_LDFLAGS=(--extra-ldflags="-L$NETTLE_LIBDIR")
fi

# -------------------------------------------------------------------- Rust ---
export CARGO_HOME=${CARGO_HOME:-$HOME/.cargo}
export RUSTUP_HOME=${RUSTUP_HOME:-$HOME/.rustup}
if ! have cargo && [ -r "$CARGO_HOME/env" ]; then . "$CARGO_HOME/env"; fi
if ! have cargo; then
  log "Installing rustup (Rust toolchain; reims-vgpu pins its own in rust-toolchain.toml)"
  curl --proto '=https' --tlsv1.2 -sSf --connect-timeout 20 --retry 5 --retry-all-errors \
    https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain stable
  # shellcheck disable=SC1091
  . "$CARGO_HOME/env"
fi
export PATH="$CARGO_HOME/bin:$PATH"
have cargo || die "cargo still missing after rustup install"
log "Rust: $(rustc --version), cargo: $(cargo --version)"

# ------------------------------------------- repo copy and the three forks ---
log "Copying the checkout to $WORK/src (scratch)"
rm -rf "$WORK/src"
mkdir -p "$WORK/src/external"
tar -C "$REPO" --exclude=./.git --exclude=./external --exclude=./_work -cf - . | tar -C "$WORK/src" -xf -
SRC="$WORK/src"

fetch_fork() { # name url commit branch
  local name=$1 url=$2 commit=$3 branch=$4 dir="$WORK/src/external/$1"
  if [ -d "$dir/.git" ] && [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)" = "$commit" ]; then
    log "Fork $name: already at ${commit:0:10}"
    return 0
  fi
  rm -rf "$dir"; mkdir -p "$dir"
  log "Fetching fork $name @ ${commit:0:10} ($url)"
  git -C "$dir" init -q
  git -C "$dir" remote add origin "$url"
  git -C "$dir" fetch -q --depth 1 origin "$commit" 2>/dev/null ||
    git -C "$dir" fetch -q --depth 1 origin "$branch" || die "cannot fetch $name from $url"
  if git -C "$dir" cat-file -e "${commit}^{commit}" 2>/dev/null; then
    git -C "$dir" checkout -q --detach "$commit"
  else
    git -C "$dir" checkout -q --detach FETCH_HEAD
    warn "$name: exact commit $commit not available; using $(git -C "$dir" rev-parse HEAD)"
  fi
}

while read -r name url commit branch; do
  [ -n "${name:-}" ] || continue
  case $name in \#*) continue ;; esac
  fetch_fork "$name" "$url" "$commit" "$branch"
done < "$REPO/kaggle/forks.lock"

# vphone-linux/build.sh expects qemu, reims-vgpu, metal2vulkan beside external/ as links.
VL="$SRC/vphone-linux"
ln -sfn "../external/qemu-vphone" "$VL/qemu"
ln -sfn "../external/reims-vgpu" "$VL/reims-vgpu"
ln -sfn "../external/metal2vulkan" "$VL/metal2vulkan"

# QEMU needs its util/mlib submodule, like vphone-linux/build.sh does.
log "QEMU: fetching util/mlib submodule"
git -C "$SRC/external/qemu-vphone" submodule update --init --depth 1 util/mlib 2>&1 | tail -2 ||
  die "could not fetch QEMU's util/mlib submodule"

# -------------------------------------------------------------- reims-vgpu ---
log "Building reims-vgpu and metal2vulkan (first build is long; static library ~800 MB)"
make -C "$VL/reims-vgpu"
PKG="$VL/reims-vgpu/target/dist-vulkan/lib/pkgconfig"
[ -d "$PKG" ] || die "reims-vgpu build produced no $PKG"

# -------------------------------------------------------------------- QEMU ---
log "Building QEMU (-M vresearch101) against reims-vgpu"
mkdir -p "$VL/qemu/build"
cfg_args=(--target-list=aarch64-softmmu --enable-pvg --enable-lzfse --enable-slirp --enable-libssh
  --enable-zstd --enable-nettle --enable-gnutls --disable-gtk --enable-sdl
  --disable-werror --disable-qom-cast-debug --prefix=/opt/vphone)
if [ "${#LZFSE_CFLAGS[@]}" -gt 0 ]; then cfg_args+=("${LZFSE_CFLAGS[@]}"); fi
if [ "${#LZFSE_LDFLAGS[@]}" -gt 0 ]; then cfg_args+=("${LZFSE_LDFLAGS[@]}"); fi
if [ "${#NETTLE_CFLAGS[@]}" -gt 0 ]; then cfg_args+=("${NETTLE_CFLAGS[@]}"); fi
if [ "${#NETTLE_LDFLAGS[@]}" -gt 0 ]; then cfg_args+=("${NETTLE_LDFLAGS[@]}"); fi
(
  export PKG_CONFIG_PATH="$PKG${NETTLE_PKGCONFIG:+:$NETTLE_PKGCONFIG}${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
  cd "$VL/qemu/build"
  if [ ! -f config.status ]; then
    ../configure "${cfg_args[@]}"
  else
    log "QEMU build already configured; ninja will rebuild only what changed"
  fi
  ninja qemu-system-aarch64
)

# ------------------------------------------------------------------ output ---
log "Collecting the install tree into $OUT"
rm -rf "$OUT"; mkdir -p "$OUT"
( cd "$VL/qemu/build" && DESTDIR="$OUT/qemu-install" ninja install >/dev/null )
[ -x "$OUT/$QEMU_BIN_REL" ] || die "install did not produce $QEMU_BIN_REL"
{
  echo "vphone-cloud emulator build"
  echo "time (UTC): $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "distro: $(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-?}")"
  echo "kernel: $(uname -r)"
  echo "cpu threads: $(nproc)"
  echo "forks (name url commit branch):"
  sed 's/^/  /' "$REPO/kaggle/forks.lock"
  echo "reims-vgpu actual: $(git -C "$SRC/external/reims-vgpu" rev-parse HEAD)"
  echo "qemu-vphone actual: $(git -C "$SRC/external/qemu-vphone" rev-parse HEAD)"
  echo "metal2vulkan actual: $(git -C "$SRC/external/metal2vulkan" rev-parse HEAD)"
  echo "install tree: $QEMU_BIN_REL (prefix /opt/vphone)"
  echo "to use in a later session: cp -a $OUT/qemu-install/opt/vphone/. /opt/vphone/ (as root)"
} > "$OUT/BUILD_INFO.txt"

log "QEMU version: $("$OUT/$QEMU_BIN_REL" --version 2>&1 | head -1 || true)"
log "Output size: $(du -sh "$OUT" | cut -f1) in $OUT"
log "Done. Save $OUT as a private Kaggle Dataset (or use it in this session)."
