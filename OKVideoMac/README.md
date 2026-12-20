# OKVideoMac

OKVideoMac 是面向 Apple Silicon Mac 的原生视频与直播客户端。源兼容性主要取决于
原生 Xtream、M3U/XMLTV、配置格式和运行时，而不是简单以 TVBox、FongMi、MiraPlay 或 CatPawOpen
等生态名称判断。最新稳定版本为 **0.9.7（Build 249）**，支持
**arm64**，最低系统为 **macOS 12.0**。公开二进制通过 Developer ID 签名、Apple 公证、
Staple 和 Gatekeeper 验证后再通过 GitHub Release 分发。

项目不内置内容源、账号、Cookie、DRM key 或私人服务配置。请只导入你有权使用
且信任的配置、脚本和媒体。

## 0.9.7（Build 249）

- 搜索过程中，新结果追加到已显示的影片之后。搜索结束时，仍停留在顶部的列表会按所选规则排序。向下浏览时保留阅读顺序。
- 点击海报时按鼠标按下时的影片处理。结果重排不会误开另一部影片，拖出卡片或目标已移除时会取消点击。
- 已加载的海报在相同请求下继续显示。调整窗口大小时，原图保留到新的分辨率准备就绪。
- 启动时只恢复一次本地首页。选择电影、电视剧等分类后，后台刷新会保留仍有效的选择。相同查询继续使用已加载的分页、筛选和滚动位置。
- 普通远程 JSON 配置只改变空白或对象字段顺序时，不再重建站点。地址、参数或站点顺序改变时仍会更新。

[发布说明](../Docs/RELEASE_NOTES_0.9.7.md)

## 0.9.6（Build 248）

- 跨多次搜索及续页请求限制未结束的 Provider 工作，减少超时请求积压。
- 优先恢复本地配置和历史，再继续远程登录，确保启动期间的源切换有效，并改进历史删除和播放会话归属。
- 在后台打开数据库，延迟加载非活动数据，并为完成标记建立索引。
- 改善原生设置导航、搜索、滚动、源检查、备份和直播节目单操作。
- 增量统计直播预览缓存占用，区分起播、时间轴和实际可见帧诊断。
- 补充 59,289 个汉字码位的离线字幕回退字体，保留原 Noto 字体及字幕模式。
- 增加三步直播快速入门图，扩充正式发布回归测试。

[发布说明](../Docs/RELEASE_NOTES_0.9.6.md)

## 0.9.5

- HLS 点播断流恢复、累计重试、范围读取和拖动。
- Node 二次模块及静态配套配置兼容，Android 桥接 0.3.81（93）。

[发布说明](../Docs/RELEASE_NOTES_0.9.5.md)

## 0.9.4

- 隔离音量偏好，拖动时即时调节，手势结束后保存最终值，避免详情页频繁刷新造成播放卡顿。
- 合并快速的字幕和音轨切换，跳过重复选择，过滤已结束播放会话的回调。
- 用户启用崩溃上报后，提供可用的 Objective-C 原始异常信息、首次抛出栈和有限的脱敏操作类型。

[发布说明](../Docs/RELEASE_NOTES_0.9.4.md)

## 当前版本

- 当前稳定版本：0.9.7（Build 249）
- Tag：`v0.9.7`，固定构建提交 `aa52fbfb8ecf96be69e3a7950cff7c7bac6569d4`。
- source release index：`OKVideoMac-0.9.7-build249-SOURCE_RELEASE_INDEX.json`。
- Developer ID、Apple Accepted、staple、Gatekeeper、安装和准确提交 CI 通过，16 项公开资产的匿名下载 SHA-256 核对一致。
- 见[发布说明](../Docs/RELEASE_NOTES_0.9.7.md)和[正式验证](../Docs/RELEASE_VALIDATION_0.9.7.md)。
- 设置保留使用偏好、内容来源、应用管理三组分类，采用原生列表和紧凑分组展示；主侧栏搜索随点播、直播、收藏、历史、设置切换范围。
- 默认原详情；保存有效 TMDB 凭据且 API／图片连接就绪后才自动使用 TMDB。
- 最低系统：macOS 12.0
- 支持架构：Apple Silicon / arm64
- 播放历史与收藏保留配置、站点和稳定媒体身份；旧记录经过迁移后仍可准确恢复，
  无法核验来源时要求用户显式修复
- 网盘登录状态按 Provider 与账号类型持久化；切换配置源只取消当前二维码交互，
  不会清除已经确认的登录状态；凭据不会写入普通配置、历史或便携备份
- Android Bridge 运行时固定 AVD 身份与正式签名；发现旧版 AVD 时可在完整备份和
 复制核验后安全迁移，失败会恢复原运行环境，旧 AVD 始终保持只读
- 左侧导航改用 AppKit 原生 Source List 与 Sidebar 材质，统一 App Store 风格的
  字号、间距、蓝色语义图标、选中状态和窗口激活状态；搜索框支持两段式 Esc
- 搜索框有文字时第一次 Esc 只清空并保持焦点，空框再次 Esc 才退出搜索
- 0.6.0 历史另行执行的 4 项真实 Android 生命周期测试与 API 35 隔离矩阵通过；
  本轮正式收口不把这些历史实机结果冒充为重跑结果
- 0.9.7 完整测试与正式发布门禁见[发布就绪记录](../Docs/RELEASE_READINESS_0.9.7.md)；稳定更新保留既有 HTTPS feed 与用户确认流程，见[自动更新](../Docs/AUTOMATIC_UPDATES.md)。

## 0.8.7 正式发布

- 版本由 0.8.6 / 139 递增为 0.8.7 / 140；Android Bridge 与固定依赖版本保持。
- 回放、画中画及播放信息的具体边界见本轮发布说明。正式构建从干净 main 的固定提交生成；签名、公证、staple、Gatekeeper、安装和16项公开资产验证均通过，见[正式验证](../Docs/RELEASE_VALIDATION_0.8.7.md)。

## 0.8.6 历史正式发布

- 官方 DMG 在用户同意后上传过滤的崩溃报告；源码配置留空。签名、公证及资产验证见[正式记录](../Docs/RELEASE_VALIDATION_0.8.6.md)。

## 0.8.5 历史正式发布

- 本机崩溃恢复、受控诊断清理与 SDK 检查有限等待。远程上传未配置。
- 弹幕文字保留填充与颜色，改用柔和黑色阴影，并统一普通屏与 Retina 屏的阴影逻辑大小。此改进已在 10 月 11 日的本地弹幕测试版提供，本次纳入稳定发布；普通视频字幕轨道未新增改动。见[发布说明补充](../Docs/RELEASE_NOTES_0.8.5_ADDENDUM.md)。
- 实际发布证据和未测范围见[正式验证](../Docs/RELEASE_VALIDATION_0.8.5.md)。

## 0.8.4 历史新增与修复

- 移除工具栏 KVO 同步回写，SwiftUI 统一管理工具栏；首页加载/空态保留真实标题。
- 48 项相关回归通过；用户确认 macOS 27.0.1 实机测试正常。

## 0.8.3 历史修复

- 移除主侧栏分隔槽，保留左侧原生半透明材质及右侧独立内容、标题栏材质。
- 侧栏按钮由窗口持续持有，切换菜单不再拆装；浅深色切换同步最初绘制帧。
- 恢复原生灰色搜索框、蓝色系统图标及清晰的本地化提示。
- APK 缺失准确报告资源错误，Release 构建拒绝不完整应用包。

## 0.8.2 历史改进

- Android Runtime 的 AVD 与指纹成套备份，失败和中断可恢复旧数据。
- 固定重建镜像、检查 AVD 卷空间、保留错误终态和失败现场。
- 0.8.1 稳定更新通道已实测检测到 0.8.2；下载和安装需用户确认。

## 0.8.1 历史改进

- CoreAudio 蓝牙设备变化崩溃修复、经用户授权的自动更新检查，以及重复上传场景的分集导航修复。
- 更新下载和安装均需用户确认；安装等待实际退出清理，正式更新源与包内可执行清单严格校验。
- 0.8.0 和本地测试通道版本需手动安装 0.8.1 正式版；后续通过稳定更新源检查新版本。

详见[发布说明](../Docs/RELEASE_NOTES_0.8.1.md)与[自动更新](../Docs/AUTOMATIC_UPDATES.md)。

## 0.8.0 历史改进：相对 0.7.3 的变化

- 部分 TVBox Java/Dex 配置卡片改用可取消的准备与原生交互，支持明确配置入口的网页与表单；
  无窗口动作可以结束，延迟原生窗口仍归当前请求。完成后只回读仍可见的原分类，不重放动作。
- 原生播放授权保持原集数与线路，用户确认后最多重新解析一次；配置登录入口只使用经过
  核验的 `[realm](auth)` 合同及同配置/同 JAR 站点，不能从 Cookie 报错推断。
- CatPaw 搜索加入 30 秒、64 条/5,000 项内存缓存，复用相同进行中搜索，调整 Node 尝试次序；
  首批结果立即显示，后续定时更新，并发仍为 20。所有已选可执行站点仍尝试第一页。
- Node 配置缓存 revision 与语义修改分开；缓存保存不会取消当前详情请求，授权身份也不跟随
  缓存 revision 改变。真实来源/账号/endpoint 变化使缓存失效，详情路径保留重试入口。
- 播放器标题、音量、时间与工具按窗口布局；全屏时视频/字幕/弹幕保持同一变换，控件和面板
  独立。进度预览、提示不再在边缘裁切，拖动、失焦、换片与全屏时清理旧悬浮。
- Seek 按当前 mpv 定位事件确认恢复，支持有效关键帧落点偏差并拒绝旧事件；确认拖到片尾时
  遵循连播设置，提前断流不自动切集。结束后重播重新加载媒体。
- 同季同版本中，序列明确的编号视频文件支持不同前缀、倒序及已建立序列的缺集；避免重复
  集号误选，排除花絮、音频和字幕。历史续播等待列表准备后切集，列表推断不写成可信持久身份。
- 私有 ADB 绑定变化时重新核验自有模拟器并有界恢复；占用探测失败不当作空闲，诊断导出不
  启动 ADB。Bridge 从 0.3.45（57）更新为 0.3.48（60）。中英文交互文字同步。

具体前后行为、识别阈值及限制见 [0.8.0 发布说明](../Docs/RELEASE_NOTES_0.8.0.md)。
0.8.0 正式分发门禁已通过，并提供已公证的公开 DMG；具体结果见正式验证记录。

## 0.7.3 历史发布内容

Full Guide、Native Xtream 短 EPG、原生弹幕、来源感知的历史/收藏与便携备份 v4
已在 0.7.3 发布，不重复算作 0.8.0 新增。详见
[0.7.3 发布说明](../Docs/RELEASE_NOTES_0.7.3.md)。

## 0.6.1 新增内容

Android Compatibility 分类显示组件、缓存、用户数据和备份，并可卸载可识别的 Managed
组件。默认保留 AVD/用户数据、登录状态、backing/encryption 文件、Android home、私有密钥、
用户数据备份及运行模式选择；External SDK 不进入删除目标。需要时可重新安装组件。
确认框显示实际计划的预计释放空间；停止无法确认时拒绝卸载，未完成事务可恢复。
详见 [0.6.1 发布说明](../Docs/RELEASE_NOTES_0.6.1.md)和
[Android 卸载与存储管理](../Docs/ANDROID_MANAGED_UNINSTALL.md)。

## 0.6.0 历史新增内容

- **Native Xtream-compatible API**：账号接入、电影/剧集分类与详情、季集导航、
  电影和剧集搜索，以及 Basic Live 分类、频道和播放。凭据保存到 macOS Keychain；
  导出配置不携带凭据，恢复后需要重新输入。
- **Native Live 兼容性**：独立的静态 HTTP 代理/HTTPS CONNECT 处理、媒体重定向、
  有界 TS/HLS 回退、取消与请求所有权保护。普通导入直播与点播保留原有加载策略。
- **简体中文 / English**：String Catalog、持久语言选择和重启切换。首次启动读取
  系统首选语言的第一项；其他语言（含繁体中文）默认显示英语。
- **来源设置与播放器面板**：整合配置入口，选集、音轨、字幕和设置面板按内容高度显示，
  适应普通窗口、缩放窗口和全屏。

0.6.0 当时不提供 Xtream EPG、回看/时移或 `direct_source`；0.7.3 已加入短 EPG，
该版尚未提供节目归档、时移或 `direct_source`。0.8.7 起支持符合条件的节目归档。
代理处理不等于完整支持 PAC、SOCKS、认证代理和逐 CDN 动态路由；复杂 HLS 仍可能
较慢，受控回退只处理已识别的保守子集。详见[发布说明](../Docs/RELEASE_NOTES_0.6.0.md)。

## 0.5.0 Android Runtime 模式与生命周期

- Android 兼容环境分为明确的 Managed Runtime 和 External SDK 两种模式。
  Managed 是普通用户的推荐默认；老用户和高级用户可确认沿用已有 SDK。
- `AndroidRuntime/runtime-selection.json` 以版本化、原子方式保存 mode 和 SDK identity。
  选择、校验或用户确认失败时不会留下半切换状态。
- 不会因为 `PATH`、`ANDROID_HOME`、Homebrew 或 Android Studio 发现 SDK 就静默切换模式。
  Managed 不读取或启动 External Android 工具，External 不触发 Managed installer。
- External 校验分开启动能力与创建/修复能力：已有兼容 AVD 时，缺少 Java 或
  `avdmanager` 不会错误阻止启动，只影响新建或修复。
- 共用的 App 私有 AVD 使用 Runtime 来源、identity、API、ABI、system image、
  AVD schema 和 Emulator 兼容信息指纹。不兼容时 fail closed，不静默删除 userdata。

- ADB transport 等待改为独立的 180 秒单调时钟窗口，再进入原有约 240 秒
  Android guest boot 阶段，冷启动不再在约 60 秒被过早清理。
- 所有 ADB 操作都通过用户选定 SDK 的私有高位端口 server，Emulator 使用同一
  环境；不连接或关闭默认 5037、Homebrew ADB 或 Android Studio ADB。
- 前 20 秒 `offline` 作为 transport 宽限期；之后最多一次目标 reconnect，并保留
  独立诊断记录。
- host GPU 完整超时且 ownership 仍正确时，才会有界回退到 software GPU
  一次；成功后持久化后端，两次失败不自动擦除 userdata。
- 设置页新增可恢复的“修复 Android Runtime”，只备份并重建
  `OKVideoMac_Runtime`，不会改动其他 AVD、普通设置、收藏或历史。
- 会识别 API 24–29 旧镜像，只对 OKVideoMac 私有无窗口
  Emulator 启用 ADB 认证兼容开关；API 30+ 仍使用私有 keypair 认证。
- 第一次真正执行 Java/Dex `csp_` 内容时，原请求会暂停并显示“Android 兼容组件”
  安装页；安装成功后自动继续，不再要求普通用户准备 Android Studio、JDK、ADB
  或 SDK。
- Managed Runtime 使用固定 API 35 Google APIs arm64 Profile、私有 JRE/SDK/ADB/
  Emulator、可续传下载、SHA-256 和 archive layout 门禁、不可变 Generation 与
  `current-runtime.json` 原子切换；失败不会覆盖旧 Runtime 或 AVD userdata。
- 退出 App 时可见窗口先快速离开屏幕；后台仍对已验证属于 OKVideoMac 的
  Emulator 优先执行 `adb emu kill`，保留完整优雅等待，必要时才分级 fallback。
  该流程是 termination single-flight，不会关闭非自有 Emulator 或用户的 ADB server。

## 0.4.1 稳定性更新

- 修复 OKVideoMac 自己启动的 Android Runtime 在重启后被误判为外部 Emulator。
- 已有健康或仍在启动中的私有 Runtime 会被自动接管，不会重复启动同一 AVD。
- 并发 Java/Dex 请求共享同一个启动任务；ADB 尚未就绪时的恢复和诊断更明确。
- 正常退出 App 时会自动关闭私有 Runtime；异常退出留下的 Runtime 可在下次启动时
  安全恢复。
- Runtime ownership 和关闭校验不会影响 Android Studio 或用户其他 AVD。

## 0.4.0 大版本变化

- **界面**：首页、搜索、详情、点播、直播和设置重新梳理层级；配置与授权改用
  系统 Window Sheet，按钮、遮罩、焦点和动画遵循原生 macOS 行为。
- **搜索与详情**：多站搜索具备 session 隔离；返回、Esc 和 Command-[ 统一为
  “先停止、再返回”；长剧集分页和详情竞态修复避免旧回调覆盖新页面。
- **播放与直播**：改进缓冲、Seek、自然 EOF 自动下一集、窗口重开、线路切换和
  直播换台；旧播放任务不能重新接管当前播放器。
- **运行时**：扩展 Native TVBox/FongMi、selected QuickJS、CatPaw/Node 和可选
  Android Bridge 路径，并明确 Supported/Partial/Selected/Experimental 边界。
- **授权与夸克**：缺少凭据会进入对应授权页；夸克在 Cookie 续期或重新扫码后
  复用稳定账号目录，清理始终只针对 receipt 的准确 `savedFID`。
- **历史与发布**：加入便携配置/历史备份，强化状态所有权；用户 DMG、内部 ZIP、
  Source Release、四份 SBOM 和 Notices 由外层哈希绑定到 exact Git commit。

## 安装

最新正式版本为 0.9.7（Build 249），已完成 Apple 公证。安装步骤：

1. 只从本仓库 [v0.9.7 GitHub Release](https://github.com/yaolin-dev/OKVideoMac/releases/tag/v0.9.7) 下载 macOS arm64 发布包；
2. 打开 `OKVideoMac-0.9.7.dmg`；
3. 将 `OKVideoMac.app` 移入 `/Applications`；
4. 从 Applications 或 Finder 正常启动。

不要使用来源不明或无法与本仓库发布哈希对应的第三方二进制。

0.9.7（Build 249）的 DMG 与 Source Release 绑定到 tag `v0.9.7` 指向的 exact
commit。最终公证并 Staple 后的 DMG SHA-256 由 GitHub Release 同名 `.sha256`
文件提供。

### Gatekeeper 与 macOS 安全

0.9.7（Build 249）正式 DMG 使用 Developer ID Application: Yao Lin
（KGG363ABK9）签名，启用 Hardened Runtime，并通过 Apple notarization、staple
和 Gatekeeper 验证。安装和运行不需要关闭任何 macOS 安全机制。

如果 macOS 阻止首次打开已从官方 Release 下载的包，可先在 Finder 中按住
Control 点击（或右键点击）App，再选择 **打开**。也可前往 **系统设置 →
隐私与安全性**，核对 App 来源后选择 **仍要打开**。

不要全局关闭 Gatekeeper、关闭 SIP、删除系统级 quarantine policy、修改系统
安全数据库或使用其他绕过 Apple 安全机制的方法。

请只使用本仓库 GitHub Releases 页面提供的正式 DMG，并核对 Release 页面公布的
SHA-256；本地开发包或来源不明的副本不属于正式发行 artifact。

## 源兼容性与 Android Compatibility Mode

| 源 / 运行时 | 状态 | 说明 |
| --- | --- | --- |
| Native Xtream | ✅ Supported | 原生认证、Movies、Series、搜索、直播和有界 EPG 查询。部分频道提供节目归档，需有效服务端时区和归档声明。不支持通用连续时移或 `direct_source` |
| Native CMS JSON | ✅ Supported | 原生 Provider 路径 |
| CMS XML API 响应 | ◐ Partial | 已覆盖核心响应映射；具体源行为可能不同 |
| FongMi 风格 JSON 配置 | ◐ Supported with limitations | 部分字段仅解析或保留，并未进入功能执行链 |
| FongMi 图片/Base64 包装 JSON | ✅ Supported | 识别单层指定格式的包装 |
| 旧版原生 QuickJS | ◐ Selected | 部分 CatVod/FongMi 风格脚本 |
| 新版 FongMi JavaScript、Python Spider | ◐ Selected | 通过可选 Android Bridge 运行 |
| CatVod/CatPaw 风格 Node `.js.md5` | ◐ Selected | 仅限使用当前受支持 Node 视频接口的源 |
| Java/Dex `csp_` Spider | 🧪 Experimental | 需要可选 Android Bridge |
| M3U / TXT 直播 | ✅ Supported | 通过独立直播源导入器使用 |
| JSON 与 TVBox/FongMi `lives` | ◐ Selected | 分组、单项静态列表或一层远程引用。多项和动态 `liveContent` 从所属点播配置导入 |
| 回放与源级时移 | ◐ Selected | 依赖回放规则、节目归档或 Provider 声明的 `timeshift` 接口，见[直播回放说明](macOS/OKVideoMac/Docs/LIVE_CATCHUP.md) |
| XMLTV EPG | ✅ Supported | 包括 M3U `tvg-url` 指向的 gzip XMLTV |
| 解析器 type 0 / 1 | ◐ Partial / ✅ Supported | WKWebView 嗅探及 JSON 解析 |
| 解析器 type 2 / 3 | 🧪 Experimental | 需对应的 Android JAR 解析类 |
| 解析器 type 4 | ◐ Selected | 并发聚合符合 flag 的 type 0/1，不递归 |

实际兼容性取决于源格式、站点类型、运行时、API 结构、解析方式及媒体行为。
能够使用部分 TVBox、FongMi、MiraPlay 或 CatPawOpen 生态中的源，并不代表对这些
生态实现完整兼容。OKVideoMac 实现了部分 FongMi 配置约定及 CatVod Spider 接口，
并支持部分 TVBox 风格的配置格式和 Spider 运行时。详细矩阵见
[`macOS/OKVideoMac/Docs/COMPATIBILITY.md`](macOS/OKVideoMac/Docs/COMPATIBILITY.md)。

### Native Mode

OKVideoMac 的启动和主要 Native Mode 功能**不要求安装 Android SDK 或
Emulator**。当前 Native 能力包括（具体边界见兼容矩阵）：

- Native Xtream 认证、Movies、Series、电影/剧集搜索、直播、短 EPG、完整节目单和部分节目归档。
- Native CMS JSON、部分 CMS XML API 响应和指定的 FongMi 图片/Base64 包装 JSON；
- M3U、TXT、JSON 静态列表与 XMLTV。
- 旧版原生 QuickJS Spider。
- Node Spider 路径；
- 原生 libmpv 点播与直播播放；
- 首页、分类、筛选、详情、搜索、收藏、历史和播放进度恢复。

动态直播使用所属 Provider 的运行时。原生站点选择 JAR 解析器时，解析阶段也会使用 Android。

### Android Compatibility Mode（Experimental / Advanced Compatibility）

Java/Dex `csp_` Spider、新版 FongMi JavaScript、Python Spider 和 JAR 解析器使用可选 Android Bridge。

需要该兼容层时，首次请求会提示安装“Android 兼容组件”。用户确认
许可证后，OKVideoMac 自动下载并管理固定版本的私有 JRE、SDK 工具、ADB、Emulator
和 API 35 Google APIs arm64 system image，不要求 Android Studio、Homebrew、
系统 Java 或命令行操作。安装目录位于 OKVideoMac 的 Application Support；大文件
不会打入 App 包体。

OKVideoMac 会自行创建并启动名为 `OKVideoMac_Runtime` 的专用无窗口 AVD；不需要
手工创建 AVD，也不使用真实 Android 设备或用户已有的普通 AVD。正式 App 已内置
`AndroidDexBridge-release.apk`，启动时会通过 `adb install -r` 自动安装或更新，
用户不需要下载或手工安装 APK。

也可前往 **设置 → Android 兼容模块** 查看当前模式、安装/修复 Managed
Runtime，或选择并确认 External SDK。历史上由 OKVideoMac 明确保存的 SDK 会按
一次性迁移规则恢复为 External；环境变量或自动发现不会改变模式。完整流程与故障排查见
[Android Bridge 设置（中文）](macOS/OKVideoMac/Docs/ANDROID_BRIDGE_SETUP_zh-CN.md)
或 [Android Bridge Setup (English)](macOS/OKVideoMac/Docs/ANDROID_BRIDGE_SETUP.md)。

## 主要能力

- Native Xtream 账号接入、Movies、Series、搜索、直播、节目单及符合条件的节目归档，无需 Android。
- 远程 URL、本地文件和粘贴 JSON 配置；
- 首页、分类、筛选、详情、多站搜索、收藏和历史；
- M3U/TXT/JSON 列表、部分动态直播、XMLTV、日期式 EPG、节目回放和源级时移。
- 源提供的 XML/JSON 弹幕、Bilibili XML 导入、弹幕搜索和本集绑定；
- libmpv 点播/直播、Seek、音量、倍速、音轨、字幕、截图和全屏；
- 原生 QuickJS、Node.js，以及可选的 Android Java/Dex、新版 FongMi JS 和 Python 运行时。
- SQLite 持久化、图片内存/磁盘缓存和播放进度恢复；
- 初始解析/加载失败时的解析器去重尝试和自动换线。

功能级别状态与证据见
[`macOS/OKVideoMac/Docs/COMPATIBILITY.md`](macOS/OKVideoMac/Docs/COMPATIBILITY.md)。
0.8.0 相对 0.7.3 的变更摘要见
[`Docs/RELEASE_NOTES_0.8.0.md`](../Docs/RELEASE_NOTES_0.8.0.md)。

## 当前已知限制与风险

- 当前只交付 arm64，不支持 Intel Mac/Universal Binary；
- Managed Android Runtime 只在 M1 / macOS 14.8.8 完成真实 Emulator E2E；
  macOS 12、13、15 的 App deployment compatibility 不等于 Runtime 实机验证；
- HDR、AV1、字幕组合和广泛性能/长时间运行矩阵尚未全部覆盖；
- 外部 Spider 兼容范围是开放的，Web 嗅探和自动换源也受上游实现影响；
- Node bundles/scripts 以高权限子进程执行，只应使用可信、可核验的来源；
- juniversalchardet 保留用于兼容性，其状态为 **Documented License
  Interpretation Risk**；**Independent Legal Review: NOT PERFORMED**；
- 项目不实施 DRM 绕过、TVBus 或 ForceTech 私有引擎。

Build 62 阶段留存的历史工程准备记录见
[`Docs/ENGINEERING_OPEN_SOURCE_READINESS_PHASE4.md`](../Docs/ENGINEERING_OPEN_SOURCE_READINESS_PHASE4.md)，
同期 juniversalchardet 兼容性审计见
[`Docs/JUNIVERSALCHARDET_ELIMINATION_AUDIT.md`](../Docs/JUNIVERSALCHARDET_ELIMINATION_AUDIT.md)。
这些材料保留为历史工程证据；Build 62/63/64/65 均不是当前 Build 137 的验证状态，
也不构成法律意见
或“无风险”保证。

## 报告问题

请使用本仓库的 GitHub issue template，并至少提供：

- OKVideoMac 版本和 build；
- macOS 版本；
- Mac 型号与架构；
- Native Mode 或 Android Compatibility Mode；
- 可重复步骤；
- 预期结果与实际结果；
- 相关且已脱敏的日志；
- 必要时说明 source/provider 类型，但不要提交私人 URL。

不要在 issue 或日志中提交 Cookie、OAuth token、私人内容源 URL、账号密码、
API key、私人媒体历史或其他个人数据。安全敏感问题请遵循
[`SECURITY.md`](../SECURITY.md)。

## Binary ↔ Source 核验

Git tag 指向的 exact release commit 才是项目源码基准；不要把移动的 `main`、
`master` 或 `latest` 当作对应源码。正式 Release 应同时提供并由统一
`SHA256SUMS` 绑定：

- source release index：`OKVideoMac-0.9.7-build249-SOURCE_RELEASE_INDEX.json`；
- binary-to-source mapping：
  [`Docs/BINARY_SOURCE_MAPPING.md`](../Docs/BINARY_SOURCE_MAPPING.md)；
- binary/source manifest：
  `OKVideoMac-0.9.7-build249-SOURCE_RELEASE_MANIFEST.json`；
- hashes：`OKVideoMac-0.9.7-build249-SHA256SUMS`；
- macOS SPDX / CycloneDX：`OKVideoMac-macOS.spdx.json`、
  `OKVideoMac-macOS.cdx.json`；
- Android SPDX / CycloneDX：`OKVideoMac-Android.spdx.json`、
  `OKVideoMac-Android.cdx.json`；
- exact APK：`OKVideoMac-0.9.7-AndroidDexBridge-release.apk`；
- exact project source：`OKVideoMac-0.9.7-build249-source.tar.gz`；
- third-party source package：
  `OKVideoMac-0.9.7-build249-third-party-source.tar.gz`；
- license package：`OKVideoMac-0.9.7-build249-licenses.tar.gz`；
- macOS artifact：`OKVideoMac-0.9.7.dmg`；
- stable update feed：`appcast.xml`，签名绑定固定版本 DMG。

本版 `v0.9.7` 固定到 Release 构建提交 `aa52fbfb8ecf96be69e3a7950cff7c7bac6569d4`。
本地验收快照不是正式 commit 身份；0.7.3 的已发布二进制、源码/发布说明快照与哈希保持不变。
0.9.7 Build 249 文件清单与生成规则见
[`Docs/SOURCE_RELEASE_PROCESS.md`](../Docs/SOURCE_RELEASE_PROCESS.md)。Build 62/63
发布准备阶段的历史工程状态保留在
[Historical Build 62 Release Readiness Record](../Docs/IMMUTABLE_RELEASE_READINESS.md)。
下载后应对照 Release 页给出的 `SHA256SUMS`，并确认 tag、exact commit、
source index 和 binary-bound manifest 一致。

## 构建与贡献

构建环境、依赖和故障排查见
[`macOS/OKVideoMac/Docs/BUILDING.md`](macOS/OKVideoMac/Docs/BUILDING.md)。
贡献规则见 [`CONTRIBUTING.md`](../CONTRIBUTING.md)。
无需证书和真实账号的自动测试、静态检查、无签名 Release 编译及其限制见
[CI 指南](../Docs/CI.md)。CI 检查产物不能作为安装包；正式发布继续使用下面的受控流程。

本地验证包：

```bash
OKVideoMac/macOS/OKVideoMac/Scripts/package-app.sh --mode local
```

Developer ID 分发与公证（只在真实证书和 notary profile 可用时执行）：

```bash
export DEVELOPER_ID_APPLICATION='Developer ID Application: …'
export OKVIDEOMAC_NOTARY_PROFILE='OKVideoMac-Notary'
OKVideoMac/macOS/OKVideoMac/Scripts/package-app.sh \
  --mode distribution \
  --notarize
```

## 上游与许可证

协议审计固定在 FongMi/TV `fongmi` 分支提交
`5fdff00a602dc56e8ba756174daef20edab024f2`。参考源码不会参与 macOS 构建。

本项目采用 GNU General Public License Version 3。完整条款见 `LICENSE`，
上游来源与本项目修改声明见 `NOTICE.md`。
