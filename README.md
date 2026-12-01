# talos-gpu-unlock

A Talos installer for the homelab's GPU node: Talos as released, plus

- **gpu-unlock** ([Zagitta/gpu-unlock](https://github.com/Zagitta/gpu-unlock)): lifts the GeForce half-rate
  FP16/BF16/TF32 (FP32 accumulate) tensor cap at boot, before `nvidia` binds the cards. The latch survives
  bus resets, FLR and driver switches; only a power-off clears it.
- **P2P**: NVIDIA's open kernel modules from [aikitoria/open-gpu-kernel-modules](https://github.com/aikitoria/open-gpu-kernel-modules)
  (a fork of tinygrad's P2P patch), so the cards reach each other over PCIe BAR1. Userspace (CUDA libraries,
  GSP firmware) is Sidero's own recipe at the same driver version.

It holds no Talos source of its own:

| Path | Holds |
|---|---|
| `pkgs`, `extensions` | submodules: [siderolabs/pkgs](https://github.com/siderolabs/pkgs) and [siderolabs/extensions](https://github.com/siderolabs/extensions), pinned to what the Talos release uses |
| `patches/pkgs`, `patches/extensions` | the changes, in `git am` order |
| `.github/workflows/build.yaml` | builds everything on push; a daily run opens an issue when Talos releases |

## The patches

| Patch | Change |
|---|---|
| pkgs 0001 | `nvidia-open-gpu-kernel-modules-production` builds aikitoria's `615.71.09-p2p` tree in full (the P2P patch touches the RM core in `src/`, which the redist archive only ships prebuilt). |
| pkgs 0002 | `gpu-unlock-pkg`: the module built against the Talos kernel, plus the firmware gpu-unlock's own Makefile extracts from NVIDIA 610.43.03. |
| extensions 0001 | `NVIDIA_DRIVER_PRODUCTION_VERSION` 615.71.09 with its checksums, so userspace matches the modules. |
| extensions 0002 | `gpu-unlock` system extension around `gpu-unlock-pkg`. |

The driver is 615.71.09, not aikitoria's newest 615.78.08: Sidero's userspace recipe takes NVIDIA's redist
archive, which does not exist for 615.78.08.

## Output

All under `ghcr.io/behappiness/talos-gpu-unlock/`, public: `installer:<talos>-<tree>`, the system
extensions it carries, and the two `*-pkg` images. `<tree>` is this repository's tree hash, so a tag names
exactly one input. The gpu-unlock firmware in them is unchanged NVIDIA binaries with NVIDIA's license
alongside, as the driver license's section 1.1(d) requires for open source OS kernels; gpu-unlock itself
claims no redistribution approval (its `firmware/NOTICE.md`).

The build cache is kept in the Actions cache (`mode=max`), so only a Talos bump recompiles the kernel.

The installer is the official extensions `amd-ucode`, `amdgpu`, `iscsi-tools` and `util-linux-tools`, these
three, and the kernel arguments `amd_iommu=on iommu=pt -module.sig_enforce`. Talos enforces module signatures
only through that argument (`CONFIG_MODULE_SIG_FORCE` is off), and modules built here are not signed with
Talos's key.

The node then loads `gpu_unlock` with `targets=all` through a `KernelModuleConfig`. Talos loads modules one
at a time in name order, so it finishes before `nvidia` binds a card.

## Updating

- **Talos release:** move both submodules (`extensions` to the release tag, `pkgs` to the ref in
  `pkg/machinery/gendata/data/pkgs` of that Talos tag), re-apply the patches (`git am -3` in each submodule,
  then `git format-patch --zero-commit --no-signature <base>..HEAD -o ../patches/<repo>`), push.
- **Driver:** change the version and checksums in extensions 0001 and the ref and checksums in pkgs 0001
  together; aikitoria publishes one branch per driver version, and the redist archive must exist for it.
- **gpu-unlock:** the ref and checksums in pkgs 0002, and `VERSION` in extensions 0002.
