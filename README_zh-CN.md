# OKVideoMac

[English](README.md) | 简体中文

**面向 Apple Silicon 的原生 macOS IPTV/点播播放器，支持 Xtream、M3U/XMLTV、
部分 TVBox/CatVod/CatPaw 风格 Provider，以及 libmpv 播放。**

[![最新版本](https://img.shields.io/github/v/release/yaolin-dev/OKVideoMac?display_name=tag&sort=semver)](https://github.com/yaolin-dev/OKVideoMac/releases/latest)
[![CI](https://github.com/yaolin-dev/OKVideoMac/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/yaolin-dev/OKVideoMac/actions/workflows/ci.yml)
![macOS 12+](https://img.shields.io/badge/macOS-12%2B-000000?logo=apple&logoColor=white)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-000000?logo=apple&logoColor=white)
[![GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)](LICENSE)

## 下载

### [下载最新稳定版本 →](https://github.com/yaolin-dev/OKVideoMac/releases/latest)

最新稳定版本为 **0.9.7（Build 249）** · macOS 12.0+ · 仅支持 Apple Silicon（arm64）。

下载已签名、公证的 [v0.9.7 DMG](https://github.com/yaolin-dev/OKVideoMac/releases/download/v0.9.7/OKVideoMac-0.9.7.dmg)，Staple、Gatekeeper、最终 DMG、安装与启动 smoke 均通过。

> 本项目是播放器与源客户端，不内置第三方内容源、账号、Cookie、解析服务或 DRM 密钥。

## 快速开始

打开 DMG，把 `OKVideoMac.app` 拖入“应用程序”并启动。Gatekeeper 和 SIP 可以保持开启。

**三步播放一个频道。** 准备一份你有权使用的 M3U 列表，里面至少有一个可用的 HTTP 或 HTTPS 频道地址。这条路径无需安装 Android 组件。

1. 打开「直播」，点击「打开直播源设置」。已有频道时，也可以直接进入设置里的直播源页面。
2. 选择「添加… → 导入本地直播文件」，打开 `.m3u` 文件。如果拿到的是列表链接，选择「通过 URL 或粘贴内容添加」，填入链接并点击「添加」。
3. 回到「直播」，选中刚导入的来源，打开一个频道播放。若频道列表为空，检查文件里是否同时包含频道名和播放地址。

![导入虚构的 M3U 列表、选择海岸频道并播放](Docs/Media/quick-start.svg)

*流程示意图使用虚构频道和原创风景插画。*

**导入 TVBox/FongMi 直播。** 单项静态 `lives` 可直接导入。配置里有多个直播项或动态 Provider 时，请打开所属点播配置，选择或同步直播源。

**什么时候需要 Android？** Java/Dex、新版 FongMi JavaScript、Python 和 JAR 解析器需要可选的 Android Bridge。确认安装前，可在安装窗口查看「预计下载」和「安装所需空间」。安装后可在设置的「Android 兼容模块」查看分类占用，详见[存储与卸载说明](Docs/ANDROID_MANAGED_UNINSTALL.md)。

## 0.9.7 新增与修复

- 搜索过程中，新结果追加到已显示的影片之后。搜索结束时，仍停留在顶部的列表会按所选规则排序。向下浏览时保留阅读顺序。
- 点击海报时按鼠标按下时的影片处理。结果重排不会误开另一部影片，拖出卡片或目标已移除时会取消点击。
- 已加载的海报在相同请求下继续显示。调整窗口大小时，原图保留到新的分辨率准备就绪。
- 启动时只恢复一次本地首页。选择电影、电视剧等分类后，后台刷新会保留仍有效的选择。相同查询继续使用已加载的分页、筛选和滚动位置。
- 普通远程 JSON 配置只改变空白或对象字段顺序时，不再重建站点。地址、参数或站点顺序改变时仍会更新。

[0.9.7 发布说明](Docs/RELEASE_NOTES_0.9.7.md) · [验证及校验和](Docs/RELEASE_VALIDATION_0.9.7.md)

## 为什么选择 OKVideoMac

- **原生 Mac 体验。** 采用 SwiftUI/AppKit，为 Apple Silicon 设计，使用原生窗口、
  Sheet、键盘交互、辅助功能和 macOS 导航，而不是重新包装移动端界面。
- **libmpv 播放。** 点播与直播基于 libmpv/FFmpeg，支持 Seek、音轨、字幕、倍速、
  截图、全屏，以及在可用线路间进行有界回退。
- **灵活的 Provider 运行时。** 支持 Native Xtream、CMS JSON 和部分 QuickJS、Node、Python、Java/Dex Spider。
- **搜索与资料库。** 多 Provider 隔离搜索、详情、收藏、历史、进度恢复和长剧集
  分段浏览。
- **macOS 直播体验。** 导入 M3U、TXT、JSON 列表，或同步兼容的 TVBox/FongMi 动态直播。可查看 XMLTV 和日期式节目表，按来源能力回看节目或在时移窗口内跳转。
- **按需启用 Android。** Provider 或解析器需要时可安装托管组件，也可手动选择兼容的外部 SDK。
- **可核验的正式发布。** 公开 DMG 经过 Developer ID 签名、Apple 公证、Staple 与
  Gatekeeper 验证，并随附哈希及对应源码/SBOM 材料。

## 兼容性速览

| 能力 | 状态 | 说明 |
| --- | --- | --- |
| 原生 macOS 界面 | 支持 | SwiftUI/AppKit，不是 Android UI 套壳 |
| Apple Silicon | 支持 | `arm64`，macOS 12.0 或更高版本 |
| 点播与 libmpv 播放 | 支持 | 实际媒体行为仍取决于源和服务器 |
| 直播与节目单 | 支持 | M3U/TXT/JSON 导入、XMLTV 与 Native Xtream 短 EPG/完整节目单 |
| TVBox/FongMi 直播 | 部分兼容 | 内联分组、静态列表及部分动态直播 |
| 直播回放与时移 | 部分兼容 | 节目归档和来源提供的时移窗口 |
| Native Xtream | 支持 | 账号认证、Movies、Series、搜索、直播、短 EPG、限时段查询的完整节目单和符合条件的归档 |
| Native CMS JSON | 支持 | 首页、分类、筛选、详情、搜索与播放地址交接 |
| 旧版原生 QuickJS | 部分兼容 | 符合已实现接口的脚本 |
| 新版 FongMi JavaScript | 部分兼容 | 需要 Android Bridge |
| Python Spider | 部分兼容 | 使用 Android Bridge 和固定依赖 |
| Node Spider | 部分兼容 | CatVod/CatPaw 风格视频接口子集 |
| Java/Dex `csp_` Spider | 实验性 | 需要 Managed Runtime 或已确认的 External SDK |
| Managed Android Runtime | 可用 | 推荐 Android 模式，仅在需要时安装 |
| 托管组件存储 / 卸载 | 可用 | 分类统计，保留用户数据和外部 SDK |
| External Android SDK | 可用 | 高级用户明确选择，不从 `PATH` 自动切换 |
| Intel Mac | 不支持 | 不提供 Intel 或 Universal Binary 正式包 |

来源格式、运行环境和播放限制详见[完整兼容性指南](OKVideoMac/macOS/OKVideoMac/Docs/COMPATIBILITY.md)和[直播回放说明](OKVideoMac/macOS/OKVideoMac/Docs/LIVE_CATCHUP.md)。

## Android Runtime：可选、按需启用

Native Xtream、CMS、旧版原生 QuickJS、Node、静态直播列表、XMLTV 和普通播放都可直接在 macOS 上运行，无需 Android。

Java/Dex `csp_` Spider、新版 FongMi JavaScript、Python Spider 和 type 2/3 JAR 解析器使用可选的 Android Bridge。动态直播取决于所属 Provider 的运行时。原生站点若选用 JAR 解析器，解析环节也需要 Android。

- **Managed Runtime（推荐）：** 首次需要 Android 环境时，OKVideoMac 先征得
  确认，再把锁定版本的 JRE/Android 组件下载到私有 Application Support 目录，
  校验后自动继续原请求。普通用户无需 Android Studio、Homebrew ADB、系统 Java、
  `ANDROID_HOME` 或手工创建 AVD。
- **External SDK（高级）：** 已有兼容 SDK 的用户可在设置中选择、验证并确认。
  Android Studio、Homebrew、`PATH` 或环境变量不会让 App 静默改变模式。

Android 兼容功能支持查看分类存储占用，并可安全卸载由 OKVideoMac 管理的 Android 组件。
默认保留 Android 用户数据、登录状态、私有 ADB 身份、用户数据备份、运行模式选择及外部 SDK。
确认框根据实际可识别的安装内容估算释放空间，不承诺固定容量。
详见 [Android 存储与卸载](Docs/ANDROID_MANAGED_UNINSTALL.md)。

Managed 安装事务与 Emulator Session 生命周期互相独立。存储、修复、许可证和当前
实机验证边界见 [Android Bridge 设置](OKVideoMac/macOS/OKVideoMac/Docs/ANDROID_BRIDGE_SETUP_zh-CN.md)。

## Provider / Spider 支持

| 源 / 运行时 | 级别 | 当前范围 |
| --- | --- | --- |
| Native Xtream | 支持 | 账号认证、Movies、Series、搜索、直播／EPG 与声明支持的节目归档；不支持 `direct_source` |
| Native CMS JSON | 支持 | 主要 Provider 路径 |
| CMS XML / Native type 4 | 部分支持 | 覆盖窄于 CMS JSON |
| 旧版原生 QuickJS | 部分兼容 | 在 macOS 上运行已实现的脚本接口及辅助功能 |
| 新版 FongMi JavaScript | 部分兼容 | 通过 Android Bridge 运行 `catvod` 模块和类式 Spider |
| Python Spider | 部分兼容 | 通过 Android Bridge 使用同步接口和固定依赖 |
| Node `.js.md5` / `node:` | 部分兼容 | CatVod/CatPaw/FongMi 风格视频接口，只覆盖部分 CatPawOpen 协议 |
| Java/Dex `csp_` | 实验性 | 通过 Android Bridge 调用部分 Spider 方法 |
| M3U / TXT | 支持 | 频道分组与多线路 |
| JSON 直播列表 | 部分兼容 | Group 数组、内嵌 `groups` 的 Live 对象和单项 `lives` 包装 |
| TVBox/FongMi `lives` | 部分兼容 | 内联分组或一层 HTTP(S) 引用。多项从所属点播配置导入 |
| 动态直播 | 部分兼容 | 部分 Java、旧版和新版 JS、Python、Node Provider 的 `liveContent` 接口 |
| XMLTV EPG | 支持 | HTTP(S)、gzip、缓存与频道匹配 |
| TVBox/FongMi 日期式 EPG | 部分兼容 | 按频道、日期和时区查询 |
| 节目回放 | 部分兼容 | 声明支持的 M3U、TVBox/FongMi 规则。Native Xtream 归档需要符合条件的历史节目和有效的服务端时区 |
| Provider 时移 | 部分兼容 | 已实现的 `timeshift` 接口及动态时间轴 |
| Parser type 0 | 部分支持 | WKWebView 媒体嗅探 |
| Parser type 1 | 支持 | JSON 解析 |
| Parser types 2 / 3 | 实验性 | Android JAR `Json` / `Mix` 解析，需要对应的类 |
| Parser type 4 | 部分兼容 | 最多并发执行三路符合条件的 type 0/1 解析器，返回首个成功结果 |

解析器 type 4 与原生站点 type 4 是两套独立机制。OKVideoMac 是独立客户端，实现了部分 TVBox、FongMi、CatVod 和 CatPaw 接口。具体兼容性因 Provider 而异。

## 隐私与内容来源

- 不内置影视片库、IPTV 服务、Provider 账号、Cookie、解析服务或 DRM 密钥。
- 由你选择有权访问的配置、脚本、播放列表和媒体。远程 Node bundle 具备较高执行
  权限，只应加载可信来源。
- 日志和诊断按设计会脱敏凭据与私人路径，但公开 Issue 前仍应人工检查内容。
- OKVideoMac 不提供 DRM 绕过；请只用于你获准访问的内容与服务。

## 系统要求

- macOS 12.0 Monterey 或更高版本；
- Apple Silicon（`arm64`），不支持 Intel Mac；
- 远程 Provider/媒体需要网络；选择 Managed Runtime 时也需要联网下载；
- 只有安装可选 Managed Android Runtime 时，才需要为相关大文件预留磁盘空间。

## 常见问题

### 这是 macOS 上的 TVBox 吗？

OKVideoMac 是独立开发的原生 macOS TVBox 风格 Provider 客户端，不是 TVBox 官方
App，也不是 Android 套壳。它实现部分兼容配置和 Spider 路径；寻找“Mac TVBox”
或“TVBox for Mac”的用户应先看兼容表，不要默认某个具体源一定可用。

### OKVideoMac 自带影视源或直播源吗？

不带。它是播放器与 Provider 客户端；配置和播放列表需由用户在有权访问的前提下
提供。App 不内置第三方片库、账号、Cookie、解析服务或 DRM 密钥。

### 需要安装 Android Studio 或 Android SDK 吗？

使用托管模式无需自行安装。需要 Android 时，App 会在你确认后安装组件。高级用户也可选择外部 SDK，详见 [Android Bridge 设置](OKVideoMac/macOS/OKVideoMac/Docs/ANDROID_BRIDGE_SETUP_zh-CN.md)。

### 为什么 Java/Dex `csp_` Spider 需要 Android？

它需要运行 Android 字节码。新版 FongMi JavaScript、Python 和 JAR 解析器也使用 Bridge。静态列表无需 Android，动态直播取决于所属 Provider。

### 支持 CatVod macOS、CatPaw macOS 或 TVBox Provider 吗？

支持范围取决于接口和运行时。QuickJS、新版 JavaScript、Node、Python 和 Java/Dex 的具体范围见上方的 Provider 表格。

### Intel Mac 可以运行吗？

不可以。当前正式版只面向 Apple Silicon；App 和可选 Android Runtime 都没有以
Intel 或 Universal Binary 组合发布。

## 已知限制

- Java/Dex 兼容仍为 Experimental。Managed API 35 Profile 已在一台
  M1 / macOS 14.8.8 上完成 Emulator/Bridge/Dex 实机 E2E；macOS 12、13、15 的
  Managed Emulator E2E 尚未验证。
- 旧版 QuickJS、新版 FongMi JavaScript、Python、Node、网盘及网页嗅探只覆盖部分接口，上游变化可能影响兼容性。
- 独立导入器不接受多项 `lives`、多层或循环引用、HLS 分片清单。多项和动态直播须从所属点播配置导入。
- [节目回放](OKVideoMac/macOS/OKVideoMac/Docs/LIVE_CATCHUP.md)取决于来源声明、保留期、时区与节目表覆盖。正在播出的节目从头看需要 M3U 明确支持。源级时移需要专门的接口，应用不为任意直播源提供连续缓冲。
- 实验性解析器 type 2/3 需要对应的 Android JAR 类。type 4 仅聚合符合 flag 的 type 0/1，不递归聚合。
- 不支持 Xtream `direct_source`、DRM 授权链和 DRM 绕过。
- 最终播放仍取决于 libmpv、codec、Header/Cookie、媒体服务器和所选 Provider。
- 大型旧数据库可能造成一次性启动停顿。

## 开发与架构

无需证书和真实账号的 CI 已覆盖 Core/Persistence 的 Debug 与 Release 测试、
全部 Node 测试、离线审计与静态检查、Android Release JVM 测试，以及主 App 的
无签名 Release 编译。只有全部任务成功，`CI required` 汇总检查才会通过。
范围、本地命令和限制见 [CI 指南](Docs/CI.md)；CI 不替代播放／界面实测及签名、公证发布流程。

仓库将核心模型/网络、SQLite 持久化、macOS UI、原生播放桥、Provider Runtime、
Managed Runtime 安装与 Android Emulator Session 分开；安装和 Session 生命周期是
彼此独立的状态机。

- [从源码构建](OKVideoMac/macOS/OKVideoMac/Docs/BUILDING.md)
- [架构说明](OKVideoMac/macOS/OKVideoMac/Docs/ARCHITECTURE.md)
- [兼容性证据](OKVideoMac/macOS/OKVideoMac/Docs/COMPATIBILITY.md)
- [参与贡献](CONTRIBUTING.md)

正式 Release 必须使用仓库受控脚本和 fail-closed 门禁；本地 Debug 编译不是公开
发布产物。

## 发布完整性

安装前可对照 [0.9.7 正式验证记录](Docs/RELEASE_VALIDATION_0.9.7.md) 中的 SHA-256 核验下载文件。记录中的签名和公证结果仅适用于该次发布的文件。

## 文档

- [0.9.7 发布说明](Docs/RELEASE_NOTES_0.9.7.md)
- [0.9.7 正式验证及校验和](Docs/RELEASE_VALIDATION_0.9.7.md)
- [发布就绪记录](Docs/RELEASE_READINESS_0.9.7.md)
- [对应源码发布流程](Docs/SOURCE_RELEASE_PROCESS.md)
- [CI 与测试范围](Docs/CI.md)
- [自动更新说明](Docs/AUTOMATIC_UPDATES.md)

- [详细项目文档](OKVideoMac/README.md)
- [兼容性指南](OKVideoMac/macOS/OKVideoMac/Docs/COMPATIBILITY.md)
- [Android Bridge 设置](OKVideoMac/macOS/OKVideoMac/Docs/ANDROID_BRIDGE_SETUP_zh-CN.md)
- [从源码构建](OKVideoMac/macOS/OKVideoMac/Docs/BUILDING.md)
- [架构说明](OKVideoMac/macOS/OKVideoMac/Docs/ARCHITECTURE.md)
- [Android 存储与卸载](Docs/ANDROID_MANAGED_UNINSTALL.md)
- [更新日志](CHANGELOG.md)
- [安全政策](SECURITY.md)

## 许可证

OKVideoMac 依据 [GNU General Public License v3.0](LICENSE) 发布。第三方组件仍受
各自许可证和声明约束。
