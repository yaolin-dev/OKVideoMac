# Android Bridge 设置

## 包内 Bridge 缺失（0.8.3）

APK 缺失准确报告为 `installingBridge` 阶段的 `bridgeAPKMissing`，不再误报 ADB 映射失败。Release 构建拒绝缺失 APK，需通过既有打包流程重新构建；本修复不重置 AVD、登录数据、私钥或备份。

[English](ANDROID_BRIDGE_SETUP.md)

Native Xtream、CMS、旧版原生 QuickJS、Node、静态直播列表、XMLTV 和普通播放都可直接在 macOS 上运行，无需 Android。

Java/Dex `csp_` Spider、新版 FongMi JavaScript、Python Spider 和 type 2/3 JAR 解析器使用可选的 Android Bridge。动态直播取决于所属 Provider 的运行时。原生站点若选用 JAR 解析器，解析环节也需要 Android。

## 默认安装流程

普通用户不需要 Android Studio、Homebrew、JDK、ADB、SDK Manager 或终端命令。

1. 首次需要 Bridge 且尚未完成安装时，当前请求暂停。
2. OKVideoMac 显示“Android 兼容组件”，列出真实下载量、所需磁盘空间、安装位置和
   Google Android SDK / Azul Zulu JRE 许可证链接。
3. 许可证不会默认勾选。用户明确同意后才能开始。
4. App 下载固定版本的组件，显示真实字节进度，并依次完成校验、解压、安装、验证
   和启用。
5. 安装和 Managed Environment Purity 全部通过后，原来的内容请求自动继续。

也可以从 **设置 → Android 兼容模块** 主动安装、查看详情、更新、修复或导出诊断。

## 运行环境选择与向后兼容

Managed Runtime 仍是默认和推荐方案。高级用户也可在设置中明确选择已有
Android SDK。External 模式是受支持的兼容路径：OKVideoMac 仅使用该 SDK
中的 `adb`、Emulator 和匹配的 arm64 system image，但仍使用 App 私有
ADB 端口、密钥、Android home 和专用 AVD。

历史上由 OKVideoMac 明确保存的 SDK 偏好只迁移一次：已通过完整校验的
Managed Generation 优先；否则保留原 External 选择。即使路径已失效，也会显示
真实错误供用户重选。不会根据 shell `PATH`、`ANDROID_HOME`、Homebrew 或
Android Studio 自动发现而静默切换到 External。

新 SDK 的选择流程为：`选择 → 校验 → 展示启动/创建修复能力 → 用户确认 →
原子切换`。校验失败或用户取消不会修改当前模式。切换前 Emulator Session
必须已停止。

## 安装内容与位置

App 包内不包含数 GB Runtime。组件按需安装到：

```text
~/Library/Application Support/OKVideoMac/AndroidRuntime/
  Generations/<generation>/{sdk,jre}
  current-runtime.json
  Downloads/
  Staging/
  Backups/
  avd/
  home/.android/
```

当前默认安装 Profile 为 API 35、Google APIs、`arm64-v8a`。JRE、Command-line
Tools、Platform Tools/ADB、Android Platform、Emulator 和 system image 均由
Catalog 固定版本、URL、大小、SHA-256、架构、许可证和 archive layout。

Runtime Generation 是不可变目录；更新先安装并验证新 Generation，再原子切换
`current-runtime.json`。AVD 在 Generation 外单独保存，所以工具升级不会覆盖
userdata。修复只重装受管组件，并保留 AVD、收藏、历史和普通设置。

## 安全与隔离

- Managed 模式的 Android/Java 子进程必须来自当前 Generation；External
  模式的 Android 工具必须来自用户明确确认的那一个 SDK。
- ADB 使用 OKVideoMac 私有高位端口和私有 keypair。
- AVD 只位于 OKVideoMac 的 `AndroidRuntime/avd`。
- 子进程使用显式构建的 `PATH`、`JAVA_HOME`、`ANDROID_HOME`、
  `ANDROID_SDK_ROOT`、`ANDROID_AVD_HOME`、`ANDROID_USER_HOME`、
  `ANDROID_EMULATOR_HOME` 和 `ADB_VENDOR_KEYS`。
- 选中 Managed 模式时，Generation 解析失败会直接报错，不会偷偷退回 Android
  Studio、Homebrew、系统 Java 或用户 shell `PATH`。
- 安装与 Emulator Session 使用两套独立 single-flight：并发安装请求共享一个安装
  事务，并发 Runtime 请求继续共享现有一个 Emulator 启动任务。
- Managed 模式不读取、不启动 External Android 工具；External 模式不调用
  Managed Installer/admission。
- 共用的 App 私有 AVD 受兼容指纹保护，指纹包含 Runtime 来源、API、ABI、
  system-image package/tag、AVD schema 和 Emulator 兼容信息。不匹配时关闭
  失败，不会静默删除或重建 userdata。

Catalog 被当作不可信输入。非 HTTPS、非白名单 host、错误 SHA-256、路径穿越、
绝对路径、重复 ID、异常 archive root、symlink escape 或解压尺寸超限都会在激活前
失败。失败或取消不会修改当前指针；已完成的安全下载可在重试时复用，部分下载支持
HTTP Range 续传。

## 常见问题

### 下载失败

检查网络后重试。可续传的 `.partial` 会保留；错误或超限文件不会被激活。

### 校验失败

该文件会被拒绝，Generation 不会生效，旧 Runtime 和 AVD 保持不变。不要从第三方
来源手工替换文件。

### 磁盘空间不足

安装前会按下载临时空间、两份展开空间和安全余量检查容量。释放空间后重试，无需
删除 AVD。

### Runtime 损坏或不兼容

在设置页选择“修复”。修复使用可恢复备份重新安装 Managed Generation，不会删除
用户其他 AVD、`~/.android/adbkey`、Android Studio SDK、收藏或历史。

### Emulator 或 Bridge 启动失败

安装成功不等于每个第三方 Spider 都兼容。先使用“导出诊断”；报告包含 Runtime
Profile、版本、Purity、ADB/Emulator/Bridge 状态和时间线，但会脱敏用户名路径，
且不包含 Cookie、Token、私人源 URL、播放地址、Spider 内容或 adb private key。

## 现有 Android SDK 模式

External 模式不下载或版本化所选 SDK，也不具备 Managed Generation 回滚能力。
校验会分开“启动能力”和“创建/修复能力”：已有且兼容的私有 AVD 即使没有
Java 或 `avdmanager` 也可启动；新建或重建 AVD 才需要两者。缺失或不兼容时
会报明确错误，不会退回另一套 SDK。

## 兼容性声明

- App 静态支持：Apple Silicon / arm64，macOS 12.0+。
- Managed API 35 Runtime 实机 E2E：Apple M1、macOS 14.8.8。
- macOS 12、13、15：尚无真实机器 Emulator E2E，不应描述为已实机验证。
- Java/Dex Spider：Selected/Experimental 子集，不保证任意 TVBox/FongMi Spider。

Android SDK/Emulator 的上游条款与信息以
[Android Developers](https://developer.android.com/studio)为准；Zulu JRE 信息以
[Azul](https://www.azul.com/downloads/)为准。

## 可恢复的 AVD 重建（0.8.2）

“修复 Android Runtime”将专用 AVD、INI、AVD manifest、兼容性指纹与连续性记录一起备份。
重建期间固定所选 system image；创建失败时恢复匹配的旧数据，将未完成的新数据保留在
`Backups/<backup>/FailedRebuild`。中断记录在正常兼容性准入前处理；所有权不明确或原始
文件缺失时停止恢复，不删除 userdata。新环境创建成功后若仅启动失败，保留该一致的新环境。

磁盘预检针对 AVD 所在卷，而非 SDK 所在卷；检查启动最低空间及新建配置的 userdata/SD 卡
容量，Emulator 自身的空间检查继续保留。重建会保留旧备份，不能借此释放备份占用的空间。
旧版本遗留备份应继续保留；不要直接删除不匹配指纹，恢复时必须核对 SDK 与原 system image。
