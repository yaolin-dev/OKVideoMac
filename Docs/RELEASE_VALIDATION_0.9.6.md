# OKVideoMac 0.9.6（Build 248）正式发布验证记录

[GitHub Release](https://github.com/yaolin-dev/OKVideoMac/releases/tag/v0.9.6)，标签 `v0.9.6` 固定构建提交 `bc8130951ea18c942f044b9862e09a580450c7c5`。适用于 Apple Silicon、macOS 12.0 及以上。Android Bridge 0.3.81（93）。

| 验证 | 结果 |
| --- | --- |
| Core Debug / Release | 各 1,384 项通过、29 项既有允许跳过、零失败 |
| App Release | 本地 218 项逻辑、49 项桌面交互全部通过，零跳过 |
| 真实媒体 | 18 项通过，含多轮跳转、可见帧确认及持续播放 75 秒 |
| 字幕 | 12 个渲染场景通过，与上一版逐文件一致。59,289 个补字码位按两种字号渲染 118,578 次，零空白和无效字形 |
| Node / Android | 89 项 Node、234 项 Android JVM、3 项 APK 清单通过。重建签名 APK 与此前版本的 544 个内部文件摘要一致 |
| 审计与静态检查 | 90 项源码审计、51 项 CI 检查、15 项崩溃配置、7 项符号检查及静态语法检查通过 |
| 托管 CI | [准确构建提交 CI](https://github.com/yaolin-dev/OKVideoMac/actions/runs/50556838893) 全部七项成功，包括 218 项 App 逻辑 |
| 播放与启动 | 包内 10 项原生播放场景、HLS 分片恢复、三种字幕解码、QuickJS/MPV/Node 运行环境与隔离数据库启动通过 |
| Developer ID | 38 个 Mach-O 的指定要求、签名和 Hardened Runtime 检查通过 |
| Apple Notarization | **Accepted**，提交 `45e0b9ec-4766-48fa-a88e-8f12855fa62a`，状态码 0 |
| Staple / Gatekeeper | DMG 和独立 App 装订、验签、Gatekeeper、只读挂载、文件一致性及独立启动检查通过 |
| 稳定更新 | 签名 appcast 与最终 DMG 的长度、版本、Build 及 EdDSA 签名核对通过 |
| 公开资产 | 16 项本机、GitHub 服务器、匿名下载的 SHA-256 一致。公开 DMG 装订及 Gatekeeper 复验通过 |

Apple 公证日志有一条无法解包 Android APK 的警告。APK 的 Android 签名、清单和全部内部文件已单独验证；macOS 公证状态为 Accepted。主程序和两个助手的必要 dSYM 匹配，11 个第三方映像的 dSYM 缺失，可能影响其崩溃符号化。字体检查验证字形可渲染，未逐字人工审校。外部实际数据源及账户可用性、macOS 12 实机、数小时连续播放和整机休眠唤醒不在本次合成验证范围内。zlib 与 MacPorts libc++/libc++abi 的两项既有原生源码来源例外仍在本次 source index 中列出，尚无可分发的准确源码归档。

## Release assets

| 文件 | SHA-256 |
| --- | --- |
| `OKVideoMac-0.9.6-AndroidDexBridge-release.apk` | `1ddd31d4d95b20a536cc6ece266f601a0ff343d08e63f2fd680080f6ab3a794d` |
| `OKVideoMac-0.9.6-build248-SHA256SUMS` | `ab105d6f281f4e0c21a5f2325d3ea16920957d5592f125c50bfb6a7dc3a4e102` |
| `OKVideoMac-0.9.6-build248-SOURCE_RELEASE_INDEX.json` | `c9d16a9818cd1c07d44235668ec9a3b1f54d2f60635b459640879823f6d41a29` |
| `OKVideoMac-0.9.6-build248-SOURCE_RELEASE_MANIFEST.json` | `24c25ab0e890cc1700db96f88f5f543091c7836fe8001a919f2749ac50501458` |
| `OKVideoMac-0.9.6-build248-licenses.tar.gz` | `3bf19e8913c04b8390258a9e918ef0a625fc0b498ff4e150b393976a52f3d98d` |
| `OKVideoMac-0.9.6-build248-source.tar.gz` | `247dac8063aa5e5b837662f407983c8f8d8d38c557597704b510a6179521f8e0` |
| `OKVideoMac-0.9.6-build248-third-party-source.tar.gz` | `d508e552ca3f7640d4d4df89b17e04f93f99f66440f5320ead288cf5f9692512` |
| `OKVideoMac-0.9.6.dmg` | `5b12820c70820896fd67714637be227da797b7e1dfe240e49a0cde6cce4581c4` |
| `OKVideoMac-0.9.6.dmg.sha256` | `1a2d3304769796e81c27af2e2a7f84cb77543448eb1da2b1bf3200085c8483ca` |
| `OKVideoMac-Android.cdx.json` | `597c31d25969b4b8c8b10cf8b733befecc80c1ef3e80b46c89af40ec60821a4c` |
| `OKVideoMac-Android.spdx.json` | `04199c50b85cbab4471c250f901444b2034523f2de55f51d27ee3a2f008c573d` |
| `OKVideoMac-macOS.cdx.json` | `4acb0915bcd5f984abdf08d301f98972d3d8dc48097fa18a25ed23f3eb8fe8c3` |
| `OKVideoMac-macOS.spdx.json` | `67f8cba83bdd362f89d5b591a7633a8b6816f8a99ae430949c012722537418b2` |
| `RELEASE_NOTES_0.9.6.md` | `d6432ed52d7503fcfad340de9394e7c10b989ff9c47f1555d51e5add9e46563e` |
| `THIRD_PARTY_NOTICES.md` | `0092a41629f07dba6d4e11edbab387381e72aa94597e7c30602ebbb12fb56224` |
| `appcast.xml` | `527099ac1594c486fef123db011f8a5ef9a61c03a68a5dcb1e9ac4a859a9f978` |
