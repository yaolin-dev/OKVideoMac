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

最新稳定版本为 **0.9.6（Build 248）** · macOS 12.0+ · 仅支持 Apple Silicon（arm64）。

下载已签名、公证的 [v0.9.6 DMG](https://github.com/yaolin-dev/OKVideoMac/releases/download/v0.9.6/OKVideoMac-0.9.6.dmg)，Staple、Gatekeeper、最终 DMG、安装与启动 smoke 均通过。

> 本项目是播放器与源客户端，不内置第三方内容源、账号、Cookie、解析服务或 DRM 密钥。

## 快速开始

打开 DMG，把 `OKVideoMac.app` 拖入“应用程序”并启动。Gatekeeper 和 SIP 可以保持开启。

**三步播放一个频道。** 准备一份你有权使用的 M3U 列表，里面至少有一个可用的 HTTP 或 HTTPS 频道地址。这条路径无需安装 Android 组件。

1. 打开「直播」，点击「打开直播源设置」。已有频道时，也可以直接进入设置里的直播源页面。
2. 选择「添加… → 导入本地直播文件」，打开 `.m3u` 文件。如果拿到的是列表链接，选择「通过 URL 或粘贴内容添加」，填入链接并点击「添加」。
3. 回到「直播」，选中刚导入的来源，打开一个频道播放。若频道列表为空，检查文件里是否同时包含频道名和播放地址。

![导入虚构的 M3U 列表、选择海岸频道并播放](Docs/Media/quick-start.svg)

*流程示意图使用虚构频道和原创风景插画。*

**什么时候需要 Android？** 部分 Java/Dex 站点需要可选兼容组件。确认安装前，可在安装窗口查看「预计下载」和「安装所需空间」。安装后可在设置的「Android 兼容模块」查看分类占用，详见[存储与卸载说明](Docs/ANDROID_MANAGED_UNINSTALL.md)。

当前发布候选为 **0.9.7（Build 249）**。[搜索与首页优化](Docs/RELEASE_NOTES_0.9.7.md) · [发布检查](Docs/RELEASE_READINESS_0.9.7.md)

## 0.9.6 新增与修复

- 跨多次搜索及续页请求限制未结束的 Provider 工作，减少超时请求积压。
- 优先恢复本地配置和历史，再继续远程登录，确保启动期间的源切换有效，并改进历史删除和播放会话归属。
- 在后台打开数据库，延迟加载非活动数据，并为完成标记建立索引。
- 改善原生设置导航、搜索、滚动、源检查、备份和直播节目单操作。
- 增量统计直播预览缓存占用，区分起播、时间轴和实际可见帧诊断。
- 补充 59,289 个汉字码位的离线字幕回退字体，保留原 Noto 字体及字幕模式。
- 增加三步直播快速入门图，扩充正式发布回归测试。

[0.9.6 发布说明](Docs/RELEASE_NOTES_0.9.6.md) · [验证及校验和](Docs/RELEASE_VALIDATION_0.9.6.md)

## 为什么选择 OKVideoMac

- **原生 Mac 体验。** 采用 SwiftUI/AppKit，为 Apple Silicon 设计，使用原生窗口、
  Sheet、键盘交互、辅助功能和 macOS 导航，而不是重新包装移动端界面。
- **libmpv 播放。** 点播与直播基于 libmpv/FFmpeg，支持 Seek、音轨、字幕、倍速、
  截图、全屏，以及在可用线路间进行有界回退。
- **灵活的 Provider 运行时。** 支持 Native Xtream、CMS JSON，以及部分 TVBox/CatVod 风格
  QuickJS、CatVod/CatPaw 风格 Node 和 Java/Dex `csp_` Spider；兼容边界明确，
  不宣称覆盖整个生态。
- **搜索与资料库。** 多 Provider 隔离搜索、详情、收藏、历史、进度恢复和长剧集
  分段浏览。
- **macOS 直播体验。** 可导入 M3U、TXT、JSON 频道列表，支持多线路和 XMLTV EPG，
  不需要 Android。
- **托管 Android Runtime。** 只有兼容的 Java/Dex Spider 真正需要 Android 时，
  App 才会安装和管理固定环境；高级用户也可明确选择兼容的 External SDK。
- **可核验的正式发布。** 公开 DMG 经过 Developer ID 签名、Apple 公证、Staple 与
  Gatekeeper 验证，并随附哈希及对应源码/SBOM 材料。

## 兼容性速览

| 能力 | 状态 | 说明 |
| --- | --- | --- |
| 原生 macOS 界面 | 支持 | SwiftUI/AppKit，不是 Android UI 套壳 |
| Apple Silicon | 支持 | `arm64`，macOS 12.0 或更高版本 |
| 点播与 libmpv 播放 | 支持 | 实际媒体行为仍取决于源和服务器 |
| 直播与节目单 | 支持 | M3U/TXT/JSON 导入、XMLTV 与 Native Xtream 短 EPG/完整节目单 |
| Native Xtream | 支持 | 账号认证、Movies、Series、搜索、Basic Live 与短 EPG；不同服务端仍有差异 |
| Native CMS JSON | 支持 | 首页、分类、筛选、详情、搜索与播放地址交接 |
| QuickJS Spider | 部分兼容 | 符合当前接口的 selected scripts |
| Node Spider | 部分兼容 | CatVod/CatPaw 风格视频接口子集 |
| Java/Dex `csp_` Spider | 实验性 | 需要 Managed Runtime 或已确认的 External SDK |
| Managed Android Runtime | 可用 | 推荐 Android 模式，仅在需要时安装 |
| 托管组件存储 / 卸载 | 可用 | 分类统计，保留用户数据和外部 SDK |
| External Android SDK | 可用 | 高级用户明确选择，不从 `PATH` 自动切换 |
| Intel Mac | 不支持 | 不提供 Intel 或 Universal Binary 正式包 |

兼容性取决于源格式、运行时、API 结构、解析要求和媒体行为，而不是只看生态名称。
准确边界见[完整兼容性指南](OKVideoMac/macOS/OKVideoMac/Docs/COMPATIBILITY.md)。

## Android Runtime：可选、按需启用

OKVideoMac 的绝大部分功能**不需要 Android**。Native Provider、QuickJS/Node
Spider、直播、XMLTV、搜索与普通播放都直接在 macOS 上运行。

只有部分 Java/Dex `csp_` Android Spider 会使用可选 Android Bridge：

- **Managed Runtime（推荐）：** 第一次真实 Dex 请求出现时，OKVideoMac 先征得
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
| TVBox/CatVod 风格 QuickJS | 部分兼容 | `home`、`category`、`detail`、`search`、`play` 与部分辅助接口 |
| CatVod/CatPaw 风格 Node `.js.md5` | 部分兼容 | 已实现的视频接口子集，不是完整 CatPawOpen 协议 |
| Java/Dex Android `csp_` | 实验性 | 通过可选 Bridge 调用部分 CatVod 风格方法 |
| M3U / TXT / JSON 直播 | 支持 | 独立直播导入器；TVBox 顶层 `lives` 尚未接入 |
| XMLTV EPG | 支持 | 远程 HTTP(S)、gzip、缓存与频道匹配 |
| Parser type 0 / 1 | 部分支持 / 支持 | WKWebView 嗅探 / JSON 解析 |
| Parser type 2 / 3 / 4 | 不支持 | 字段可以解析，但没有完整执行路径 |

OKVideoMac 实现的是部分 TVBox、CatVod、CatPaw 风格接口，不是这些项目的官方
客户端，也不保证所有公开或私有 Provider 都能使用。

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

正常使用不需要，Managed Runtime 也不需要。只有部分 Java/Dex Android Spider
需要 Android 时，OKVideoMac 才会在你确认后下载并管理环境；External SDK 只是
可选的高级模式。

### 为什么 Java/Dex `csp_` Spider 需要 Android？

这类 Provider 包含 Android 字节码。OKVideoMac 通过私有 Android Bridge 运行已
支持的子集；Native、QuickJS、Node、直播和 XMLTV 路径都不使用它。

### 支持 CatVod macOS、CatPaw macOS 或 TVBox Provider 吗？

支持部分 CatVod/FongMi 风格 QuickJS API 和部分 CatVod/CatPaw 风格 Node 视频
接口；Java/Dex 仍为实验性。不能据此理解为完整兼容 TVBox、CatVod、CatPaw 或
CatPawOpen 生态。

### Intel Mac 可以运行吗？

不可以。当前正式版只面向 Apple Silicon；App 和可选 Android Runtime 都没有以
Intel 或 Universal Binary 组合发布。

## 已知限制

- Java/Dex 兼容仍为 Experimental。Managed API 35 Profile 已在一台
  M1 / macOS 14.8.8 上完成 Emulator/Bridge/Dex 实机 E2E；macOS 12、13、15 的
  Managed Emulator E2E 尚未验证。
- QuickJS、Node、网盘和网页嗅探只覆盖已实现接口，上游变化可能需要后续适配。
- TVBox/FongMi 顶层 `lives` 及选定回放规则见[支持范围](OKVideoMac/macOS/OKVideoMac/Docs/LIVE_CATCHUP.md)；parser type 2/3/4 与 DRM 不受支持。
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

安装前可对照 [0.9.6 正式验证记录](Docs/RELEASE_VALIDATION_0.9.6.md) 中的 SHA-256 核验下载文件。记录中的签名和公证结果仅适用于该次发布的文件。

## 文档

- [0.9.6 发布说明](Docs/RELEASE_NOTES_0.9.6.md)
- [0.9.6 正式验证及校验和](Docs/RELEASE_VALIDATION_0.9.6.md)
- [发布就绪记录](Docs/RELEASE_READINESS_0.9.6.md)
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
