# DEVLOG: multi-vendor KernelSU

This fork of `diabl0w/KernelSU` adds vivo/iQOO support on top of the existing
generic + Samsung jailbreak compat layer. The result is a single Manager that
installs the right flavor on each device:

| Vendor | Kernel-side mechanism | ksud command | LKM variant |
|---|---|---|---|
| Generic (Pixel / most GKI) | `kernel/core/init.c` default path | `boot-patch` | `<kmi>_kernelsu.ko` |
| Samsung (KDP / RKP / DEFEX) | `kernel/compat/` + `static_key` detection | `boot-patch` | `<kmi>_kernelsu.ko` |
| vivo / iQOO | `block_modules=vr` (native module blacklist) | `boot-patch-vivo` | `<kmi>_vivo_kernelsu.ko` |

## Why generic and Samsung share a ko, but vivo does not

- **Generic vs Samsung** differs only at runtime inside the kernel. The
  `kernel/compat/` layer probes for Samsung-only symbols with
  `symbol_resolver.c` and flips `static_key`s. On non-Samsung kernels the
  static key stays off and the code path is a plain NOP. One ko per KMI
  covers both.
- **vivo** rejects LKMs whose `vermagic` does not contain the literal token
  `vivo`. The vermagic is baked into the ko at compile time. We therefore
  build a second ko per KMI with the vermagic injected, and rename the
  module to `vivo_pm_mgr` so `/proc/modules` scrapers do not find the string
  `kernelsu`.

## Why we do NOT repack vendor_boot

`diabl0w/KernelSU` upstream adds a native in-kernel `block_modules=`
mechanism (see commit `block kernel modules at boot via native
module_blacklist`). When the kernel sees `block_modules=vr` in its
`ksu_config`, it refuses to load any module named `vr` at module init.

This is a strictly better path than physically stripping `vr.ko` from the
vendor_boot cpio — vendor_boot layouts vary across vivo models and kernel
versions, and leaving it untouched avoids one more partition rewrite.

The user flashes a patched `init_boot` only. `vendor_boot` is not touched.

## Code layout

```
kernel/compat/         Samsung KDP/RKP/DEFEX runtime adaptation (from diabl0w)
kernel/infra/
  symbol_resolver.c    Version-independent kallsyms lookup with CFI handling
userspace/ksud/src/
  boot_patch.rs        + classify_boot_image(path) -> &'static str
                       + patch_vivo(args)          (adds "vr" to block_modules)
                       + KsuConfigArgs::ensure_block_module(name)
  cli.rs               + Commands::BootPatchVivo, BootInfo::ClassifyImage
  cli_non_android.rs   mirror of the above for host-side testing
manager/app/src/main/java/me/weishu/kernelsu/ui/
  util/KsuCli.kt       + isVivoFamilyDevice()
                       + classifyBootImage(uri): "init_boot" | "vendor_boot" | "unknown" | null
                       installBoot(..., vivoPatch) toggles the ksud command and _vivo KMI suffix
  screen/install/
    InstallScreen.kt   vivoPatch state, defaults to isVivoFamilyDevice()
    InstallUiState.kt  vivoPatch field + onToggleVivoPatch action
    InstallMaterial.kt UI toggle (advanced options, top position)
    InstallMiuix.kt    UI toggle (same)
.github/workflows/
  ddk-lkm.yml          + inputs.vivo (vermagic injection + module rename)
  build-lkm-vivo.yml   new: mirrors build-lkm.yml with vivo: true
  build-manager.yml    build-ksud depends on both build-lkm and build-lkm-vivo
  release.yml          accepts v* tag in addition to samsung-v*; glob picks up vivo artifacts
```

## Release artifact naming

Per KMI:

```
lkm-aarch64-<kmi>_kernelsu.ko        # generic + Samsung variant (module name: kernelsu)
lkm-aarch64-<kmi>-vivo_kernelsu.ko   # vivo variant (module name: vivo_pm_mgr, vermagic contains "vivo")
```

ksud auto-packs both so the Manager only needs to pick the KMI string.

## Device detection

`isVivoFamilyDevice()` matches `Build.MANUFACTURER` or `Build.BRAND`
containing `vivo` or `iqoo` (case-insensitive). On a hit, the UI toggle
defaults to on. The user can override.

For images loaded from file, the Manager can call
`ksud boot-info classify-image <path>` to tell init_boot from vendor_boot.
This lets the UI warn the user when they pick `vendor_boot.img` — on this
fork they should pick `init_boot.img` and let `block_modules` handle `vr`.

## vivo vermagic coverage

Device-tested strings baked into `ddk-lkm.yml`:

- `android12-5.10` / `android13-5.10`: `5.10.233-android12-9-g28b19682acbc-dirty`
- `android14-6.1`: `6.1.145-android14-11-maybe-dirty`

Other KMIs use a generic template like `${KERNEL_VER}.0-android${ANDROID_VER}-0-maybe-dirty`.
The build prints a `WARNING` for these. If a real device rejects the generic
template, capture the real vermagic (`uname -a` + `cat /proc/version`) and
add a `case` branch in `ddk-lkm.yml`.

## Things explicitly NOT done

- No cpio-level stripping of `vr.ko` from vendor_boot. `block_modules=` does
  the job without touching that partition.
- No new `kernel/compat/vivo.c`. vivo does not need runtime kernel-side
  branches at this time — the vermagic + rename + block_modules trio is
  enough. Revisit if a future vivo security module needs it.
- No branding / package-name / signing changes. Keeps the fork a drop-in
  contribution candidate upstream.
