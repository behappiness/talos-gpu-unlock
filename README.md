# talos-gpu-unlock

A Talos installer for the homelab's GPU node: Talos as released, plus

- **gpu-unlock** ([Zagitta/gpu-unlock](https://github.com/Zagitta/gpu-unlock)): lifts the GeForce half-rate
  FP16/BF16/TF32 (FP32 accumulate) tensor cap at boot, before `nvidia` binds the cards. The latch survives
  bus resets, FLR and driver switches; only a power-off clears it.
- **P2P**: NVIDIA's open kernel modules from [aikitoria/open-gpu-kernel-modules](https://github.com/aikitoria/open-gpu-kernel-modules)
  (a fork of tinygrad's P2P patch), so the cards reach each other over PCIe BAR1. Userspace (CUDA libraries,
  GSP firmware) is Sidero's own recipe at the same driver version.
- **i2c-smbus**: `i2c-piix4` (the AMD chipset's SMBus, where the DIMMs sit) and `i2c-dev` (`/dev/i2c-*`), both
  in-tree but off in the Talos kernel config, built as modules from the same kernel source.
- **OpenRGB** ([codeberg.org/OpenRGB](https://codeberg.org/OpenRGB/OpenRGB)) as a one-shot extension service at
  boot, to turn the G.Skill DIMMs' lighting off; the modules forget it at every power cycle.

It holds no Talos source of its own:

| Path | Holds |
|---|---|
| `pkgs`, `extensions` | submodules: [siderolabs/pkgs](https://github.com/siderolabs/pkgs) and [siderolabs/extensions](https://github.com/siderolabs/extensions), pinned to what the Talos release uses |
| `patches/pkgs`, `patches/extensions` | the changes, in `git am` order |
| `openrgb/` | the OpenRGB extension: a Dockerfile (Debian 13 slim plus OpenRGB's official `.deb`, both pinned), its manifest and service |
| `.github/workflows/build.yaml` | builds everything on push and PRs on the owner's homelab runner (PRs from other people's forks on GitHub's); a daily run opens a PR for each newer input |

## The patches

| Patch | Change |
|---|---|
| pkgs 0001 | `nvidia-open-gpu-kernel-modules-production` builds aikitoria's `615.71.09-p2p` tree in full (the P2P patch touches the RM core in `src/`, which the redist archive only ships prebuilt). |
| pkgs 0002 | `gpu-unlock-pkg`: the module built against the Talos kernel, plus the firmware gpu-unlock's own Makefile extracts from NVIDIA 610.43.03. |
| extensions 0001 | `NVIDIA_DRIVER_PRODUCTION_VERSION` 615.71.09 with its checksums for the toolkit and the open-module extension, so userspace and labels match the modules. |
| extensions 0002 | `gpu-unlock` system extension around `gpu-unlock-pkg`. |
| pkgs 0003 | `i2c-smbus-pkg`: `i2c-piix4` and `i2c-dev` built against the Talos kernel (copied out of its source with a one-line `Kbuild`). |
| extensions 0003 | `i2c-smbus` system extension around `i2c-smbus-pkg`. Upstream first: a siderolabs/pkgs PR setting both `=m` in the kernel config would make this a plain copy, like `gpio-pinctrl`. |

OpenRGB is not a patch: it is our own extension in `openrgb/`, an ordinary image in the extension layout
(`manifest.yaml`, `rootfs/`). Talos has no libraries for a Qt program, so the service carries its own Debian
userland under `/usr/local/lib/containers/openrgb`. Talos runs extension services with every device allowed;
the service binds `/dev`, waits for `i2c_dev` and `i2c_piix4` and for its configuration, runs
`openrgb --noautoconnect --config /tmp $OPENRGB_ARGS` and stops once it succeeds. The arguments come
from the machine config:

```yaml
apiVersion: v1alpha1
kind: ExtensionServiceConfig
name: openrgb
environment:
  - OPENRGB_ARGS=-d 0 -m off -d 1 -m off # indices from --list-devices: both DIMMs are "ENE DRAM"
```

Every pinned value lives in a `vars.yaml` that the patches add next to the package (bldr lets the deepest
`vars.yaml` win), never in a file Sidero edits, so Sidero's own version bumps do not conflict with a Talos bump.

The driver is 615.71.09, not aikitoria's newest 615.78.08: Sidero's userspace recipe takes NVIDIA's redist
archive, which does not exist for 615.78.08.

## Output

All under `ghcr.io/behappiness/talos-gpu-unlock/`, public: `installer:<talos>-<inputs>`, the system
extensions it carries (`openrgb` included), and the `*-pkg` images. `<inputs>` hashes the inputs (submodule pins and
`patches/`, `openrgb/`), so a tag names exactly one input and a docs or CI change rebuilds nothing. The gpu-unlock firmware in them is unchanged NVIDIA binaries with NVIDIA's license
alongside, as the driver license's section 1.1(d) requires for open source OS kernels; gpu-unlock itself
claims no redistribution approval (its `firmware/NOTICE.md`).

The build cache is kept in GHCR (`buildcache:pkgs`, `buildcache:extensions`, `buildcache:openrgb`, `mode=max`; a package the workflow creates, so its token may use it), which every
branch and PR reads, so only a Talos bump recompiles the kernel, once. An Actions cache would be per branch: a PR
could not read the kernel the watcher's branch had built. The builder runs without garbage collection: its
default keeps ~10% of the disk, less than the kernel build stage, so each `make` target after the first compiled
the kernel again.

The installer is the official extensions `amd-ucode`, `amdgpu`, `iscsi-tools` and `util-linux-tools`, ours
(`gpu-unlock`, `i2c-smbus`, the NVIDIA pair, `openrgb`), and the kernel arguments `amd_iommu=on iommu=pt -module.sig_enforce`. Talos enforces module signatures
only through that argument (`CONFIG_MODULE_SIG_FORCE` is off), and modules built here are not signed with
Talos's key.

The node then loads `gpu_unlock` with `targets=all` through a `KernelModuleConfig`. Talos loads modules one
at a time in name order, so it finishes before `nvidia` binds a card.

## Updating

The daily `watch` job (`.github/watch.sh`) does it: for each input with a newer version it pushes a
`bump/...` branch with the new pin, the checksums and the re-applied patches, opens a PR as the watcher app (GitHub
emails the owner), which runs the build. Merge once the build is green; the node then upgrades to the
installer that build pushed. If the patches no longer apply, it opens an issue instead.

| Input | Newer means | Changes |
|---|---|---|
| Talos | a new stable release | both submodules (`pkgs` to the ref in that tag's `pkg/machinery/gendata/data/pkgs`) |
| P2P driver | aikitoria's newest `<version>-p2p` branch with an NVIDIA redist archive, or new commits on it | ref and checksums in pkgs 0001, version and checksums in extensions 0001 |
| gpu-unlock | `VERSION` on its `main` | ref and checksums in pkgs 0002 (and the NVIDIA inputs if its `NV` moved), `VERSION` in extensions 0002 |
| OpenRGB | Codeberg's latest release | the Debian 13 `.deb` URL and checksum in `openrgb/Dockerfile`, the version in its manifest (the Debian base image stays pinned) |

By hand, e.g. after an issue: check out the new bases in the submodules, `git am -3` the patches, resolve,
then `git format-patch --zero-commit --no-signature <base>..HEAD -o ../patches/<repo>` and push.
