# kaggle/

Notes and scripts for the goal: run the virtual iPhone inside a Kaggle notebook
(Linux x86-64, 4 cores, 29 GB RAM, 2x NVIDIA T4, up to 12 hours, 20 GB saved disk).

The upstream repo is Windows-only at its app layer. This folder adapts the Linux side
that already exists in this repo (`vphone-linux/` and the three forks in `external/`).

## Credits

This repository is an unofficial copy of
[atomsprout/vphone-windows](https://github.com/atomsprout/vphone-windows) by atomsprout.
All credit for the virtual iPhone, the Windows app, the Linux flow and the graphics
libraries belongs to the original authors:

- [atomsprout/vphone-windows](https://github.com/atomsprout/vphone-windows) - the Windows
  port this copy comes from.
- [YahiaAngelo/vphone-linux](https://github.com/YahiaAngelo/vphone-linux) - the Linux
  stack and its QEMU fork.
- [Lakr233/vphone-cli](https://github.com/Lakr233/vphone-cli) - the device tooling and
  `vphoned`.
- [steelbrain/reims-vgpu](https://github.com/steelbrain/reims-vgpu) and
  [steelbrain/metal2vulkan](https://github.com/steelbrain/metal2vulkan) - the GPU path.
- QEMU - the CPU emulator.

The `kaggle/` folder is the only new work in this copy. It holds scripts and notes to try
the Linux side on Kaggle. The upstream licence and legal notes still apply; no Apple
files are included.

## Step 1: find out what Kaggle allows

`probe.sh` reports the notebook's limits. It changes nothing. It checks:

- OS, root or sudo, apt-get;
- CPU, RAM, /dev/shm;
- free disk on `/`, `/kaggle/tmp`, `/kaggle/working`;
- GPU (nvidia-smi, /dev/nvidia*, /dev/udmabuf);
- Vulkan devices and `VK_EXT_external_memory_host`;
- kernel pieces the Linux creation flow uses: `vhost_vsock`, `usbip` (`vhci_hcd`), FUSE;
- `vm.max_map_count`;
- network to GitHub and Apple's update server;
- which build tools are already installed.

### Probe result (Dec 30, 2026)

Ran on Kaggle with GPU T4 x2 and Internet on, notebook `rowhanissick/vphone-cloud-probe`
(version 2, about 30 s):

- root, Ubuntu 24.04.4 LTS, kernel 6.18.67+, apt-get works;
- 4 x86-64 cores (Xeon 2.00 GHz), 31.3 GB RAM, 14 GB `/dev/shm`;
- scratch `/tmp` has 2500 GB free; `/kaggle/working` has 20 GB (saved);
- 2x Tesla T4, driver 580.178.04, 15360 MiB each; `/dev/nvidia0/1/ctl/uvm/uvm-tools` present;
- Vulkan: no ICD json files, `vulkaninfo` missing (package `vulkan-tools`);
- modules: `fuse` loaded, `vhost_vsock` and `vhci_hcd` NOT loaded;
- `/dev/fuse` and `/dev/vhost-vsock` missing; `usbip` and `fusermount3` missing;
- `vm.max_map_count = 65530` (need 1048576 or more);
- network to GitHub and Apple OK;
- tools: git, python3, gcc, g++, ninja, cmake, make, pkg-config, 7z, curl, unzip, socat;
  missing: cargo, rustc, clang, lld, meson, 7zz, zstd.

So the phone folder must be made outside Kaggle (no `/dev/fuse`, no `/dev/vhost-vsock`),
and the GPU path still needs NVIDIA Vulkan files in the notebook.

### Run it

1. On Kaggle, create a notebook (or import `vphone-cloud.ipynb` from this folder).
2. In notebook settings choose:
   - **Accelerator: GPU T4 x2**
   - **Internet: on** (needs a phone-verified account)
3. Make the private repo readable from the notebook. One of:
   - **Kaggle Secret** named `GITHUB_TOKEN`: a GitHub fine-grained token with
     read-only access to `rowhanissick/vphone-cloud`. The notebook reads it with
     `kaggle_secrets.UserSecretsClient`.
   - Or make the repo public while testing (no token needed).
4. Run the notebook cells. Save or copy the probe output.

## Step 2: build the emulator (Phase 2)

The notebook's Phase 2 cells run `build-emulator.sh`. It installs the build packages and
Rust, fetches the three forks at the commits in `forks.lock` (a tarball has no submodules),
builds reims-vgpu/metal2vulkan and QEMU (`-M vresearch101`) in scratch, and writes the
install tree to `/kaggle/working/vphone-build-out`. Save that folder as a private Kaggle
Dataset so later sessions skip the build.

Build fix: QEMU needs nettle 3.10 or newer, but Ubuntu 24.04 has 3.9.1. The script now
builds a static nettle 3.10.1 from source in scratch and points QEMU to it with
`PKG_CONFIG_PATH` and `--libdir`. Runs 3 and 4 failed on this; run 5 has the fix.

### Build result (Dec 30, 2026)

Version 5 finished with exit code 0. `qemu-system-aarch64 --version`:
`QEMU emulator version qemu-vphone-0.1.0_QEMU-10.2.2_10.1.3_hybrid`.
Output: `/kaggle/working/vphone-build-out`, 663 MB (694 MB on disk), in about 40 minutes
including wait time, on 4 cores. Save that folder as a private Dataset.

### Vulkan probe result (Dec 31, 2026)

- `rowhanissick/vphone-cloud-vulkan-probe` version 1 (GPU T4 x2): no NVIDIA Vulkan
  library and no Vulkan device. The Kaggle image has no Vulkan ICD files.
- `rowhanissick/vphone-cloud-vulkan-probe-cpu` version 1 (no GPU): after installing
  `mesa-vulkan-drivers`, `vulkaninfo` finds `llvmpipe` (lavapipe), Vulkan 1.4.318,
  LLVM 20.1.2, with `VK_EXT_external_memory_host`.
- So software Vulkan works on Kaggle, but it runs on the CPU and is slow.
- GPU notebook version 3 (NVIDIA ICD check plus lavapipe fallback) is queued for a T4.

## What the probe decides

| Probe result | What it means for the plan |
|---|---|
| `VK_EXT_external_memory_host` present on a T4 Vulkan device | The GPU path can work. Then build QEMU + reims-vgpu from the forks. |
| Missing Vulkan driver in the image | Install NVIDIA Vulkan files or use another render path first. |
| `vhost_vsock` usable | `vphoned` control works the standard way. If not, the forks' userspace vsock relay must be used. |
| No module loading / no FUSE (`vhci_hcd`, `apfs.ko`) | The normal `vphone-linux` create flow cannot run in the container. Making the phone must then use user-space paths, or the phone folder must be made elsewhere and attached as a Kaggle Dataset. |
| Scratch disk under 75 GB | Making a phone in one session is likely out of space. |

## Known gaps (to solve after the probe)

- Kaggle gives 20 GB of saved disk; a finished phone folder is about 16 GB and the
  download plus working tree needs about 75 GB. Scratch space must carry the build.
- No display server: SDL needs a dummy/offscreen video driver or Xvfb.
- The project tested only NVIDIA desktop cards; T4 is untested by upstream.
- The phone image cannot be redistributed. Attach your own as a **private** Kaggle Dataset.
