# Magpie 无头超分引擎插件 (v1.0.0)

本插件基于开源项目 [**Blinue/Magpie**](https://github.com/Blinue/Magpie) 的 **`Magpie.Core`** 原生 C++ 渲染内核自编译而成，完全剥离了 Magpie 的 WinUI 窗口与系统托盘图标，由 KisakiGals 直接驱动完成窗口捕获与多通道 HLSL 超分渲染。

## 特性亮点

- **开箱即用、零弹窗**：从内置插件市场安装即可使用，不会弹出 Magpie 原生窗口或额外托盘图标。
- **内置 19 套 Galgame 分档预设**：完整保留 Anime4K 分档（能效区 / 性能区 / 4K 旗舰区）及 FSR / FSRCNNX / ACNet / Lanczos / CRT-Geom / 整数 2x 通用预设，并支持导入自定义 `ScalingModes.json`。
- **自动超分 + 全局热键双模式**：在游戏详情页「…」菜单中可按作品独立开启「Magpie 超分」并覆写档位；启动游戏稳定后自动超分（跳过小于 `400×300` 的启动器弹窗），游玩中随时按 `Win+Alt+A` 切换。
- **深度会话联动**：超分全屏期间「仅前台计时」正常累计、`F12` 游玩路径截图优先保存超分后高清画面，且游戏退出时自动退出后台引擎释放显存。

## 许可与致谢

- 上游内核与官方 HLSL 着色器：[Blinue/Magpie](https://github.com/Blinue/Magpie)（以 **GPL-3.0** 协议开源）。
- 无头宿主封装源码位于本仓库 [`plugins/magpie-upscaler/native/`](native/)，同样以 **GPL-3.0** 开源并由 GitHub Actions 自动编译构建。
