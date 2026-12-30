#!/usr/bin/env bash
# kaggle/vulkan-probe.sh - does the Kaggle T4 offer Vulkan with VK_EXT_external_memory_host?
# Installs vulkan-tools, finds the NVIDIA Vulkan driver file, and reports what is there.
set -u
say() { printf '\n== %s\n' "$*"; }
ok() { printf '  ok    %s\n' "$*"; }
warn() { printf '  WARN  %s\n' "$*"; }

say "Before installing"
ls -la /usr/share/vulkan/icd.d /etc/vulkan/icd.d 2>/dev/null | sed 's/^/  /'
echo "  nvidia libs:"
ls /usr/lib/x86_64-linux-gnu/libGLX_nvidia* /usr/lib/x86_64-linux-gnu/libvulkan_nvidia* \
   /usr/lib/x86_64-linux-gnu/nvidia/* 2>/dev/null | sed 's/^/    /' || echo "    (none)"

say "Install vulkan-tools"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get install -y -qq vulkan-tools libvulkan1 2>&1 | tail -3
command -v vulkaninfo >/dev/null && ok "vulkaninfo present" || warn "vulkaninfo still missing"

say "Make an ICD file if none exists"
if ! ls /usr/share/vulkan/icd.d/*.json /etc/vulkan/icd.d/*.json >/dev/null 2>&1; then
  lib=$(ls /usr/lib/x86_64-linux-gnu/libGLX_nvidia.so.0 2>/dev/null || true)
  if [ -z "$lib" ]; then
    lib=$(ls /usr/lib/x86_64-linux-gnu/libGLX_nvidia.so* 2>/dev/null | head -1 || true)
  fi
  if [ -n "$lib" ]; then
    mkdir -p /usr/share/vulkan/icd.d
    cat > /usr/share/vulkan/icd.d/nvidia_icd.json <<EOF
{
    "file_format_version" : "1.0.0",
    "ICD": {
        "library_path": "$lib",
        "api_version" : "1.3.280"
    }
}
EOF
    ok "wrote nvidia_icd.json -> $lib"
  else
    warn "no libGLX_nvidia found; trying libvulkan1 only"
  fi
else
  ok "an ICD json already exists"
fi

say "Vulkan devices"
if command -v vulkaninfo >/dev/null; then
  vulkaninfo --summary 2>&1 | grep -E 'deviceName|driverName|apiVersion|driverInfo|ERROR' | sed 's/^/  /' || true
  if vulkaninfo 2>/dev/null | grep -q 'VK_EXT_external_memory_host'; then
    ok "a Vulkan device has VK_EXT_external_memory_host"
  else
    warn "no Vulkan device with VK_EXT_external_memory_host was found"
  fi
else
  warn "vulkaninfo missing; cannot test"
fi

say "Can apt provide an NVIDIA Vulkan driver?"
apt-cache search nvidia | grep -iE 'vulkan|gl-580|driver-580' | head -10 | sed 's/^/  /' || true

say "Fallback: software Vulkan (lavapipe)"
apt-get install -y -qq mesa-vulkan-drivers 2>&1 | tail -2
if vulkaninfo --summary 2>&1 | grep -qi 'llvmpipe'; then
  ok "lavapipe (llvmpipe) device found"
  vulkaninfo --summary 2>&1 | grep -E 'deviceName|driverName|apiVersion' | sed 's/^/  /' || true
  if vulkaninfo 2>/dev/null | grep -q 'VK_EXT_external_memory_host'; then
    ok "lavapipe has VK_EXT_external_memory_host"
  else
    warn "lavapipe has no VK_EXT_external_memory_host"
  fi
else
  warn "lavapipe not found"
fi
echo "  done"
