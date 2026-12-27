<div align="center">

<img src="docs/banner.jpg" alt="KisakiGals Banner" width="100%" />

<br />

<h3>面向 Windows 的现代化本地 Galgame 收藏、计时与百科管理器</h3>

<p><em>「无论何时，都想与她们再次相见。」</em></p>

<p>
  <a href="https://musalunar.github.io/KisakiGals/">
    <img src="https://img.shields.io/badge/官方发布页-国内高速下载-0f6cbd?style=for-the-badge&logo=cloudflare&logoColor=white" alt="官方发布页（国内高速下载）" />
  </a>
  <a href="https://github.com/MusaLunar/KisakiGals/releases/latest">
    <img src="https://img.shields.io/badge/GitHub_Releases-立即获取-1f2328?style=for-the-badge&logo=github&logoColor=white" alt="GitHub Releases" />
  </a>
  <a href="CHANGELOG.md">
    <img src="https://img.shields.io/badge/Changelog-更新日志-334155?style=for-the-badge&logo=keepachangelog&logoColor=white" alt="更新日志" />
  </a>
  <a href="docs/VIBE_CODING_PLUGIN_GUIDE.md">
    <img src="https://img.shields.io/badge/Plugins-开发插件-475569?style=for-the-badge&logo=visualstudiocode&logoColor=white" alt="开发插件" />
  </a>
</p>

<p>
  <a href="https://github.com/MusaLunar/KisakiGals/releases/latest">
    <img src="https://img.shields.io/github/v/release/MusaLunar/KisakiGals?style=flat-square&color=0f6cbd&label=Release" alt="Latest Release" />
  </a>
  <a href="https://github.com/MusaLunar/KisakiGals/releases">
    <img src="https://img.shields.io/github/downloads/MusaLunar/KisakiGals/total?style=flat-square&color=157347&label=Downloads" alt="Downloads" />
  </a>
  <a href="https://github.com/MusaLunar/KisakiGals/stargazers">
    <img src="https://img.shields.io/github/stars/MusaLunar/KisakiGals?style=flat-square&color=d97706&label=Stars" alt="GitHub Stars" />
  </a>
  <img src="https://img.shields.io/badge/Platform-Windows%2010%2F11%20x64-0078D4?style=flat-square&logo=windows&logoColor=white" alt="Windows 10/11 x64" />
  <img src="https://img.shields.io/badge/Built_with-Flutter-02569B?style=flat-square&logo=flutter&logoColor=white" alt="Built with Flutter" />
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/License-AGPL--3.0-555555?style=flat-square" alt="AGPL-3.0 License" />
  </a>
</p>

<p>
  <a href="#核心特性">
    <img src="https://img.shields.io/badge/-核心特性-2d333b?style=flat-square" alt="核心特性" />
  </a>
  <a href="#界面预览">
    <img src="https://img.shields.io/badge/-界面预览-2d333b?style=flat-square" alt="界面预览" />
  </a>
  <a href="#下载与安装">
    <img src="https://img.shields.io/badge/-下载与安装-2d333b?style=flat-square" alt="下载与安装" />
  </a>
  <a href="#插件生态">
    <img src="https://img.shields.io/badge/-插件生态-2d333b?style=flat-square" alt="插件生态" />
  </a>
  <a href="#从源码构建">
    <img src="https://img.shields.io/badge/-从源码构建-2d333b?style=flat-square" alt="从源码构建" />
  </a>
  <a href="#致谢与许可">
    <img src="https://img.shields.io/badge/-致谢与许可-2d333b?style=flat-square" alt="致谢与许可" />
  </a>
</p>

</div>

---

## 核心特性

| 模块 | 说明 |
| :--- | :--- |
| **主页与游戏库** | 聚光灯主推卡、本周 / 本月 / 总计时长概览、待玩清单与动态时间线；游戏库支持 2:3 封面网格与紧凑列表切换、多维筛选栏、批量管理、R18 隐私遮罩，拖入 `.exe` 或目录即可直接入库。 |
| **九源元数据与全景百科** | 并行检索 **VNDB、Bangumi、月幕GAL、Hikarinagi、Steam、鲲Gal、TouchGal、DLsite、CnGal**，自动合并封面、评分与离线中文标签；提供 7 大工作台全景百科（资料 / 媒体画廊 / 动画 / 音乐 / 漫画 / 轻小说 / 站点发布页检索）。 |
| **无感计时与游玩路径** | 秒级进程追踪，支持仅前台计时与运行时计时双模式，最小化至托盘照常记录；游戏内按 `F12` 截屏留念并撰写分支笔记，形成每部作品的专属时间线。 |
| **取消游戏置顶与原生托盘** | 在作品详情页「…」菜单中按作品独立开关 **取消游戏置顶**（解决部分全屏游戏强制抢占顶层的问题，可选开启持续守护）；搭配原生 Win11 质感托盘右键弹窗，实时展示会话与最近游玩直启。 |
| **智能存档探测与原子备份** | 自动探测常见引擎存档目录，退出游戏后自动创建存档快照，恢复前强制留保护备份；采用相对路径与设备标识记录，便携目录整包拷贝即可跨设备自动重定位。 |
| **统计分析与 AI 助手** | 按周 / 月 / 全时段汇总游玩时段、星期分布、个人评分墙与偏好标签词云；支持接入 DeepSeek、OpenAI、通义、智谱及本地 Ollama 等模型，结合真实游玩数据生成总结与推荐。 |
| **开放插件市场与 LE 转区** | 内置插件市场支持多镜像加速安装，也支持本地 `.zip` 导入（严格 Manifest v1 与 SHA-256 校验）；官方提供 [`locale-emulator`](plugins/locale-emulator) 插件，可在作品详情菜单按作开关转区启动。 |
| **现代桌面质感与流畅体验** | Windows 11 Fluent 2 视觉体系，浅色净白与深色中性炭灰双外观随心切换，内置 **Source Han Sans（思源黑体）** 与低配流畅模式，开箱即用。 |

---

## 界面预览

<div align="center">
  <img src="docs/screens/home.png" alt="主页总览" width="100%" />
  <br />
  <sub>主页总览 · 聚光灯主推卡、游玩统计与最近游玩货架</sub>
</div>

<br />

| 游戏库 | 作品详情与游玩路径 |
| :---: | :---: |
| ![游戏库](docs/screens/library.png) | ![作品详情](docs/screens/detail_top.png) |

<details>
<summary><b>展开查看全部界面截图（多源入库 / 游玩统计 / AI 助手 / 设置中心 / 编辑信息）</b></summary>

<br />

| 多源入库 | 游玩统计 |
| :---: | :---: |
| ![多源入库](docs/screens/add_game.png) | ![游玩统计](docs/screens/stats_info.png) |

| AI 助手 | 设置中心 |
| :---: | :---: |
| ![AI 助手](docs/screens/ai_page.png) | ![设置中心](docs/screens/settings_system.png) |

| 编辑游戏信息 |
| :---: |
| ![编辑信息](docs/screens/edit_sheet.png) |

</details>

---

## 下载与安装

<p>
  <a href="https://musalunar.github.io/KisakiGals/#download">
    <img src="https://img.shields.io/badge/Windows_安装版-国内镜像高速下载-0f6cbd?style=for-the-badge&logo=windows&logoColor=white" alt="下载 Windows 安装版（国内高速）" />
  </a>
  <a href="https://musalunar.github.io/KisakiGals/#download">
    <img src="https://img.shields.io/badge/Windows_便携版-绿色免安装下载-157347?style=for-the-badge&logo=files&logoColor=white" alt="下载 Windows 便携版" />
  </a>
  <a href="https://github.com/MusaLunar/KisakiGals/releases">
    <img src="https://img.shields.io/badge/GitHub_Releases-全部历史版本-24292f?style=for-the-badge&logo=github&logoColor=white" alt="GitHub Releases 全部版本" />
  </a>
</p>

| 版本形态 | 文件名 | 特点与适用场景 |
| :--- | :--- | :--- |
| **Windows 安装版** | `KisakiGals-1.2.1-setup.exe` | 标准 64 位简体中文安装向导，自动配置开始菜单与快捷方式；覆盖升级与卸载均不触碰用户数据。 |
| **Windows 便携版** | `KisakiGals-1.2.1-portable.zip` | 绿色免安装，解压后运行 `kisakigals.exe`；数据库、封面、存档与插件均存放在同级 `data/` 目录，整包拷贝即可迁移。 |

- **运行环境**：Windows 10 (1809) 及以上 64 位系统（Windows 11 可体验 Mica / Acrylic 窗口材质）；随包已内置 MSVC 运行库与思源黑体。
- **使用提示**：
  - **搜索与筛选**：按 `Ctrl+F` / `Ctrl+K` 快速聚焦标题栏搜索框，在游戏库页直接实时过滤本地库。
  - **LE 转区启动**：在 **设置 → 插件与关于 → 浏览插件市场** 安装 **Locale Emulator 转区启动** 并配置本机 [`LEProc.exe`](https://github.com/xupefei/Locale-Emulator) 路径，随后在作品详情页右上角「…」菜单按作开关。
  - **取消游戏置顶**：在作品详情页右上角「…」菜单打开 **取消游戏置顶** 即可解除全屏强制置顶；可在 **设置 → 游戏与启动** 开启持续守护。

---

## 插件生态

KisakiGals 支持通过内置插件市场在线安装或导入本地 `.zip` 插件包，欢迎社区开发者共同扩展功能：

<p>
  <a href="docs/VIBE_CODING_PLUGIN_GUIDE.md">
    <img src="https://img.shields.io/badge/Vibe_Coding_指南-零基础用_AI_开发插件-0f6cbd?style=for-the-badge&logo=gitbook&logoColor=white" alt="Vibe Coding 插件开发指南" />
  </a>
  <a href="docs/PLUGIN_DEVELOPMENT.md">
    <img src="https://img.shields.io/badge/Plugin_Spec-插件协议与分发规范-334155?style=for-the-badge&logo=markdown&logoColor=white" alt="插件开发技术规范" />
  </a>
  <a href="plugins/index.json">
    <img src="https://img.shields.io/badge/Marketplace-官方插件索引-1f2328?style=for-the-badge&logo=json&logoColor=white" alt="官方插件索引" />
  </a>
  <a href="plugins/locale-emulator">
    <img src="https://img.shields.io/badge/Official_Plugin-Locale_Emulator_转区-475569?style=for-the-badge&logo=googletranslate&logoColor=white" alt="Locale Emulator 官方插件" />
  </a>
</p>

---

## 从源码构建

需要 **Flutter 3.x**、**Visual Studio 2022（C++ 桌面开发工作负载）**；如需打包安装向导另需 **Inno Setup 6**。

```powershell
flutter pub get
flutter build windows --release
powershell -File tool/package.ps1 -Version 1.2.1
```

<p>
  <a href="DIRECTORY.md">
    <img src="https://img.shields.io/badge/Architecture-工程目录与架构说明-334155?style=flat-square&logo=diagramsdotnet&logoColor=white" alt="工程目录与架构说明" />
  </a>
  <a href="docs/OVERVIEW_AND_DESIGN.md">
    <img src="https://img.shields.io/badge/Design-功能概览与设计规范-475569?style=flat-square&logo=fluentd&logoColor=white" alt="功能概览与设计规范" />
  </a>
  <a href="https://github.com/MusaLunar/KisakiGals/issues">
    <img src="https://img.shields.io/badge/Issues-反馈问题与建议-0f6cbd?style=flat-square&logo=github&logoColor=white" alt="反馈问题与建议" />
  </a>
</p>

---

## 致谢与许可

### 开源参考

| 项目 | 启发与参考 |
| :--- | :--- |
| [Locale Emulator](https://github.com/xupefei/Locale-Emulator) | Windows 非 Unicode 日文游戏转区启动工具（通过官方插件联动 `LEProc.exe`） |
| [The-Order](https://github.com/Ph-Rank/The-Order) | 多源全景游戏探索百科、跨媒体关联与制作人员组织架构启发 |
| [ChronoTide](https://github.com/hardman1314/-Chrono.Tide-) | 多源元数据刮削、VNDB 标签中文化资源、启动与存档管理思路 |
| [ReinaManager](https://github.com/huoshen80/ReinaManager) | 账号体系与多源元数据整合、存档备份策略与界面风格启发 |
| [SearchGal](https://github.com/Moe-Sakura/SearchGal) | 资源搜索多站点聚合思路与结果呈现 |
| [LunaBox](https://github.com/Saramanda9988/LunaBox) | 元数据服务实现对照 |

元数据与搜索数据来自 Bangumi、VNDB、月幕GAL、Hikarinagi、Steam、KunGal、TouchGal、DLsite、CnGal 及各社区站点，版权归原站点与投稿者所有。

### 开源协议

- 本项目基于 **[AGPL-3.0](LICENSE)** 开源发布。
- 内置 VNDB 标签中文词典来源于 ChronoTide（MIT）；内置字体采用 Adobe 开源的 [Source Han Sans（思源黑体）](https://github.com/adobe-fonts/source-han-sans)（SIL OFL 1.1）。
- 本项目与任何商业发行商无关，仅供学习与个人收藏管理使用，请通过正规渠道支持喜爱的作品与开发者。

---

<div align="center">
  <sub>KisakiGals v1.2.1 · Built with Flutter for Windows</sub>
</div>
