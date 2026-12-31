# Roadmap: run vphone on Kaggle

Short plan for running the virtual iPhone in a Kaggle notebook (Linux x86-64, 4 cores,
29 GB RAM, 2x NVIDIA T4, 20 GB saved disk, up to 12 hours). Based on the repo's Linux
path (`vphone-linux/` and the forks in `external/`), not on the Windows app.

## Decisions

### Where the phone image is made: outside Kaggle

**Decision: make the phone folder on a separate Linux host, not in the Kaggle notebook.**
Use a Linux machine (own PC or cloud VM) that allows root, kernel modules and FUSE,
with about 100 GB free disk and 16 GB RAM. Run the repo's Linux flow there:

```sh
cd vphone-linux
./setup/setup.sh
./setup/create-vm.sh --device iPhone17,3 --ios 27.0.1 --scale 2
```

The phone is a folder (`Disk.img`, `nvram.bin`, `ecid`, `config.plist`, `SEPStorage`,
boot ROMs, about 16 GB). It contains Apple software, so it stays private.

**Why not in Kaggle:** the create flow needs kernel modules (`vhci_hcd` for USB/IP,
`apfs.ko` for APFS, `vhost_vsock`) and FUSE (`sshfs`), plus about 75 GB of disk. A
Kaggle container usually has none of these (the probe will confirm).

### How the phone image is attached: private Kaggle Dataset

**Decision: upload the finished phone folder as a private Kaggle Dataset**, and copy it
to scratch at the start of each session. Do not write to `/kaggle/input` (read-only) and
do not keep it in `/kaggle/working` (20 GB limit, includes the 64 GB sparse `Disk.img`).

- One dataset: the phone folder. Optional second dataset: prebuilt emulator binaries
  (QEMU + reims-vgpu built once for the Kaggle Ubuntu image), to skip a long build
  every session.
- In the notebook: copy the phone folder to `/kaggle/tmp` (scratch, not saved), check
  free space first, then start QEMU from there.
- A change you want to keep (new phone state) must be exported and uploaded again.
  Session state is lost otherwise.

## Phases

| Phase | Goal | Done when |
|---|---|---|
| 0 | Repo and probe (done) | `kaggle` branch has `probe.sh`, notebook and this plan |
| 1 | Know the notebook limits (done) | Probe run on Dec 30, 2026: root, Ubuntu 24.04.4, 4 cores, 31.3 GB RAM, 2500 GB scratch, 2x Tesla T4. No Vulkan ICD, no `/dev/fuse`, no `/dev/vhost-vsock`, `vm.max_map_count=65530` |
| 2 | Build the Linux emulator (done) | QEMU + reims-vgpu built on the Kaggle image with nettle 3.10.1 from source; `/kaggle/working/vphone-build-out`, 663 MB. Save as private dataset |
| 3 | Make the phone | Phone folder made on a Linux host and uploaded as private dataset |
| 4 | Boot headless on Kaggle | Notebook starts the phone on T4; a screenshot shows the lock or home screen |
| 5 | Use it | Tap/swipe from the notebook, app install, screenshots saved to `/kaggle/working` |

## Risks and fallbacks

| Risk | Effect | Fallback |
|---|---|---|
| **No kernel modules** (`vhci_hcd`, `apfs.ko`, `vhost_vsock`) | Create flow fails in the container. `vphoned` control does not work without `vhost_vsock`. | Make the phone outside Kaggle. Control with QMP (touch, keys, screendump) only. Or build QEMU from the atomsprout fork, which has a userspace vsock relay (`virtio-vsock-user-pci`). |
| **No FUSE** | Probe: module `fuse` is loaded, but `/dev/fuse` and `fusermount3` are missing, so `sshfs` cannot mount. | Same: create outside Kaggle. Not worth rewriting the create flow for v1. |
| **Vulkan on T4** | The Kaggle image may have no NVIDIA Vulkan driver file, or the T4 driver may lack `VK_EXT_external_memory_host`. Then reims-vgpu cannot start and the screen stays black. | Probe `vulkaninfo` first. Try installing matching NVIDIA Vulkan files in the container. Last resort: software Vulkan (lavapipe), very slow. Untested: upstream tested only an RTX 4080 SUPER. |
| **No display** | The SDL window cannot open on a headless notebook. | Try Xvfb (userspace X server, no kernel module) or SDL's offscreen/dummy video driver. View the phone as images in notebook output; send input through QMP. Refresh is slow, not real-time video. |
| **Disk and time** | Scratch is not guaranteed (about 70-90 GB), 12 h per session, phone copy takes time and space, 4 cores only. | Copy phone to scratch at start; keep build in the prebuilt dataset; keep the phone small (`--scale 2`, trimmed services); expect slow app launches under TCG with 4 cores. |
| **Apple files** | The phone folder holds Apple software. | Keep the dataset private; never publish or share it. |

## Probe results (Phase 1, done Dec 30, 2026)

Notebook `rowhanissick/vphone-cloud-probe`, GPU T4 x2, Internet on, version 2:

- root, Ubuntu 24.04.4 LTS, kernel 6.18.67+, apt-get works;
- 4 cores, 31.3 GB RAM, 14 GB `/dev/shm`, 2500 GB free on `/tmp`, 20 GB on `/kaggle/working`;
- 2x Tesla T4 (driver 580.178.04, 15360 MiB), `/dev/nvidia*` nodes present;
- Vulkan: no ICD json files, `vulkaninfo` missing;
- `fuse` loaded; `vhost_vsock` and `vhci_hcd` NOT loaded; `/dev/fuse` and `/dev/vhost-vsock` missing;
- `usbip`, `fusermount3` missing; `vm.max_map_count = 65530`;
- network to GitHub and Apple OK;
- missing tools: cargo, rustc, clang, lld, meson, 7zz, zstd (the build script installs them).

What it means: scratch disk is enough for the build. Making the phone stays outside Kaggle.
T4 Vulkan is still unknown: install `vulkan-tools` and NVIDIA Vulkan files, then check
`VK_EXT_external_memory_host`.

### Vulkan check (Dec 31, 2026)

- GPU notebook `rowhanissick/vphone-cloud-vulkan-probe` version 1 (T4 x2): no NVIDIA
  Vulkan library, no Vulkan device (the image has no Vulkan ICD files).
- CPU notebook `rowhanissick/vphone-cloud-vulkan-probe-cpu` version 1 (no GPU):
  `mesa-vulkan-drivers` gives `llvmpipe` (lavapipe), Vulkan 1.4.318, LLVM 20.1.2,
  with `VK_EXT_external_memory_host`.
- So software Vulkan works on Kaggle, but it runs on the CPU and is slow.
- GPU notebook version 3 (NVIDIA ICD check plus lavapipe fallback) is queued for a T4.

## Build fix (Phase 2)

QEMU configure needs nettle 3.10 or newer; Ubuntu 24.04 ships 3.9.1. Notebook versions 3
and 4 failed there. `build-emulator.sh` now builds static nettle 3.10.1 from source in
scratch and passes `PKG_CONFIG_PATH` and `--libdir` to QEMU. Notebook version 5 runs with
this fix.

## Immediate next step

Phase 2 passed (version 5, Dec 30, 2026). Save `/kaggle/working/vphone-build-out` as a
private Dataset. Then Phase 3: make the phone folder on a Linux host with root.

The Vulkan probe version 3 is queued for a T4. When it runs, read its log and update
this file. The CPU probe shows lavapipe has `VK_EXT_external_memory_host`, so a slow
software Vulkan path exists if the T4 has no NVIDIA Vulkan driver.
