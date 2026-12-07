# 厂商适配使用说明

本仓库在 `diabl0w/KernelSU` 基础上增加了 vivo/iQOO 支持，与原有的三星适配并存。使用上基本无感——Manager 会自动识别机型。

## 支持矩阵

| 机型 | 内核机制 | Manager 操作 | 刷入的 ko |
|---|---|---|---|
| 通用（Pixel 等 GKI 标准机） | 默认路径 | 正常使用 | `<kmi>_kernelsu.ko` |
| 三星 | KDP / RKP / DEFEX 运行时绕过 | 正常使用 | `<kmi>_kernelsu.ko` |
| vivo / iQOO | 内核原生 `block_modules=vr` | "vivo / iQOO 适配" 开关默认开启 | `<kmi>_vivo_kernelsu.ko` |

## 通用机型

和原版 KernelSU 一样使用。Manager 从发布包里按 KMI 挑选 `*_kernelsu.ko`，内核启动后不会误触任何厂商专用路径。

## 三星机型

**不需要任何额外操作。** 内核模块加载时会用 `kallsyms` 探测三星的 KDP / RKP / DEFEX 符号，有则自动启用对应绕过（零开销的 jump label）。详情见 `kernel/compat/` 和 `symbol_resolver.c`。

## vivo / iQOO 机型

Manager 的 Install 页面 → 展开"高级选项" → **vivo / iQOO 适配** 开关，vivo 机型默认已开启。

打开开关后：
1. 会自动给内核加 `block_modules=vr` 参数，开机时屏蔽 vr.ko 的反 root 检测
2. 自动选择 `<kmi>_vivo_kernelsu.ko` 变体（vermagic 含 `vivo`，模块名为 `vivo_pm_mgr`）
3. 只需修补 **init_boot.img**，不要去动 vendor_boot

### 常见问题

**Q：我选了 vendor_boot.img，可以吗？**
不推荐。本仓库靠内核内置的 module_blacklist 阻止 vr.ko 加载，不需要重打 vendor_boot。选 init_boot.img 就够。

**Q：开机后仍然反复重启？**
可能是 vivo 的 vermagic 字符串和我们预埋的不匹配。解决办法：
1. 在另一台能正常开机的 vivo 机上 `uname -a` 和 `cat /proc/version`，记下完整字符串
2. 在 `.github/workflows/ddk-lkm.yml` 的 case 分支里为该 KMI 加一行
3. 重新发布

目前已内置的 vermagic：
- `android12-5.10` / `android13-5.10`: `5.10.233-android12-9-g28b19682acbc-dirty`
- `android14-6.1`: `6.1.145-android14-11-maybe-dirty`
- 其他 KMI: 通用模板 `${KERNEL_VER}.0-android${ANDROID_VER}-0-maybe-dirty`

**Q：root 检测仍然报警？**
我们已经把 vivo 变体的模块名改成 `vivo_pm_mgr`，`/proc/modules` 里看不到 `kernelsu` 字样。如果还有应用能检测到，具体说明是哪一个。

## 开发者

详见 `DEVLOG-VENDORS.md`。
