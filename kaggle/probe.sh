#!/usr/bin/env bash
# kaggle/probe.sh - report what a Kaggle notebook gives us for running vphone.
# Reads only: installs nothing and changes nothing. Safe to run again.
set -u
say() { printf '\n== %s\n' "$*"; }
ok() { printf '  ok    %s\n' "$*"; }
warn() { printf '  WARN  %s\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }

say "System"
printf '  user: %s (uid %s)\n' "$(id -un 2>/dev/null || echo '?')" "$(id -u)"
if [ -r /etc/os-release ]; then . /etc/os-release; printf '  distro: %s\n' "${PRETTY_NAME:-?}"; fi
printf '  kernel: %s\n' "$(uname -r 2>/dev/null)"
printf '  arch: %s\n' "$(uname -m)"
if [ "$(id -u)" = 0 ]; then ok "running as root"; else
  have sudo && warn "not root; sudo exists" || warn "not root; no sudo"; fi
have apt-get && ok "apt-get present" || warn "apt-get missing"

say "CPU and memory"
printf '  threads: %s\n' "$(nproc 2>/dev/null || echo '?')"
(grep -m1 'model name' /proc/cpuinfo 2>/dev/null | sed 's/^/  /') || true
awk '/^MemTotal|^MemAvailable|^SwapTotal/ {printf "  %s %.1f GB\n", $1, $2/1048576}' /proc/meminfo 2>/dev/null
if [ -d /dev/shm ]; then
  df -h /dev/shm 2>/dev/null | tail -1 | sed 's/^/  \/dev\/shm: /'
fi

say "Disk"
for p in / /tmp /var/tmp /kaggle /kaggle/tmp /kaggle/working; do
  [ -e "$p" ] && df -BG --output=target,avail "$p" 2>/dev/null | tail -1 | sed 's/^/  free: /'
done
if [ -w /kaggle/tmp ] || [ -w /tmp ]; then
  d=/kaggle/tmp; [ -d "$d" ] && [ -w "$d" ] || d=/tmp
  avail=$(df -BG --output=avail "$d" 2>/dev/null | tail -1 | tr -dc 0-9)
  [ "${avail:-0}" -ge 75 ] && ok "scratch ($d) has ${avail} GB free; 75 GB needed to make a phone" \
    || warn "scratch ($d) has ${avail:-?} GB free; 75 GB needed to make a phone"
fi

say "GPU"
if have nvidia-smi; then
  nvidia-smi -L 2>&1 | sed 's/^/  /'
  nvidia-smi --query-gpu=name,driver_version,memory.total --format=csv,noheader 2>&1 | sed 's/^/  /'
else
  warn "nvidia-smi missing; is the GPU accelerator on?"
fi
ls /dev/nvidia* /dev/dri /dev/udmabuf 2>/dev/null | sed 's/^/  dev: /' || true

say "Vulkan"
ls /usr/share/vulkan/icd.d /etc/vulkan/icd.d 2>/dev/null | sed 's/^/  icd: /' || warn "no Vulkan ICD json files"
if have vulkaninfo; then
  vulkaninfo --summary 2>&1 | grep -E 'deviceName|driverName|apiVersion|driverInfo' | sed 's/^/  /' || true
  if vulkaninfo 2>/dev/null | grep -q 'VK_EXT_external_memory_host'; then
    ok "a Vulkan device has VK_EXT_external_memory_host"
  else
    warn "no Vulkan device with VK_EXT_external_memory_host was found"
  fi
else
  warn "vulkaninfo missing (package vulkan-tools)"
fi

say "Kernel pieces the Linux route needs"
for m in vhost_vsock vhci_hcd fuse; do
  [ -d "/sys/module/$m" ] && ok "module $m is loaded" || warn "module $m is NOT loaded"
done
grep -q '^nodev[[:space:]]*fuse$' /proc/filesystems 2>/dev/null && ok "fuse filesystem listed" \
  || warn "fuse filesystem not listed"
for d in /dev/vhost-vsock /dev/fuse; do
  if [ -e "$d" ]; then
    [ -r "$d" ] && [ -w "$d" ] && ok "$d is readable and writable" || warn "$d exists but is not read/write for us"
  else warn "$d is missing"; fi
done
printf '  vm.max_map_count = %s (need 1048576 or more)\n' "$(cat /proc/sys/vm/max_map_count 2>/dev/null || echo '?')"
have usbip && ok "usbip present" || warn "usbip missing"
have fusermount3 && ok "fusermount3 present" || warn "fusermount3 missing (sshfs needs it)"

say "Network"
for u in https://github.com https://updates.cdn-apple.com https://github.com/rowhanissick/vphone-cloud; do
  if have curl && curl -sSI --max-time 15 "$u" >/dev/null 2>&1; then ok "$u reachable"; else warn "$u NOT reachable"; fi
done

say "Tools"
for t in git python3 pip3 cargo rustc gcc g++ clang lld ld.lld meson ninja cmake make pkg-config 7z 7zz zstd curl unzip socat; do
  if have "$t"; then printf '  have  %-14s %s\n' "$t" "$(command -v "$t")"; else printf '  miss  %s\n' "$t"; fi
done
printf '  note: Rust, Swift and rcodesign are installed by the setup scripts if missing.\n'

say "Done"
echo "  Copy this whole output back for the next step."
