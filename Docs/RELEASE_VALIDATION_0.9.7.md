# OKVideoMac 0.9.7（Build 249）正式发布验证记录

[GitHub Release](https://github.com/yaolin-dev/OKVideoMac/releases/tag/v0.9.7) 的标签 `v0.9.7` 固定构建提交 `aa52fbfb8ecf96be69e3a7950cff7c7bac6569d4`。适用于 Apple Silicon、macOS 12.0 及以上。Android Bridge 沿用 0.3.81（93）。发布附件中的说明和源码保留构建时版本。

| 验证 | 结果 |
| --- | --- |
| Core Debug / Release | 各 1,384 项通过，29 项按既有清单跳过，零失败 |
| App Release | 222 项逻辑、52 项桌面回归通过，零跳过。包含本次新增的七项回归 |
| 搜索与首页 | 覆盖增量更新、首批与尾批结果、点击归属、海报复用、配置变化、分类筛选、分页和滚动位置 |
| 兼容性专项 | 使用本版原生动态库执行 57 项 App 测试，覆盖动态直播归属与刷新、节目回放、时移、解析器及 QuickJS。包含合成测试，未对任意第三方服务作可用性保证 |
| 真实媒体 | 18 项通过，使用本机回环媒体验证播放、跳转、可见帧和持续播放 |
| 字幕 | 12 个场景与上一正式版逐文件一致。59,289 个补字码位按两种字号渲染，118,578 次检查通过 |
| Node / Android | 89 项 Node、234 项 Android JVM、3 项 APK 清单通过。签名证书和 544 个 APK 内部文件与上一版一致 |
| 源码与静态检查 | 93 项含签名 APK 的审计、51 项 CI 脚本测试、15 项崩溃配置、7 项符号检查及静态检查通过 |
| GitHub Actions | [构建提交 CI](https://github.com/yaolin-dev/OKVideoMac/actions/runs/50582170454) 和 [主分支 CI](https://github.com/yaolin-dev/OKVideoMac/actions/runs/50585035161) 各七项通过 |
| 签名与启动 | 38 个 Mach-O 通过 Developer ID 和 Hardened Runtime 检查，QuickJS、MPV/FFmpeg、Node/V8 和隔离启动通过 |
| Apple Notarization | **Accepted**，提交 `f874f50b-c7da-4c9e-9a13-2ec3c1240503`，状态码 0 |
| 安装与分发 | DMG 和独立 App 均已装订，通过签名、Gatekeeper 和只读挂载安装检查。公开 DMG 复验通过 |
| 更新和资产 | appcast 和 DMG 的更新签名、版本、长度均已校验。16 项本地产物、GitHub 服务端摘要和匿名下载内容的 SHA-256 一致 |

Apple 返回一条警告，无法解包内置 Android APK，公证不覆盖其中的可执行内容。APK 的签名、清单和 544 个内部文件已独立核验。主程序和两个助手的 dSYM 匹配，11 个第三方映像仍缺少调试符号，可能影响崩溃定位。源码索引保留 zlib 与 MacPorts libc++/libc++abi 两项既有例外，尚无可分发的准确源码归档。

本次兼容性说明依据当前源码、合成测试和已有阶段记录。未复测全部第三方服务或账号、所有 macOS 真机组合、Android 模拟器端到端流程、整机休眠唤醒和数小时连续播放。字体检查只验证渲染结果，未逐字人工审校。

候选 CI 首次运行时未能解析锁定的 Chaquopy 17.2.0 插件，App 任务因此未启动。保留相同提交和依赖版本重跑失败任务后，七项检查全部通过。主分支对同一提交的七项检查也全部通过。

## Release assets

| 文件 | SHA-256 |
| --- | --- |
| `OKVideoMac-0.9.7-AndroidDexBridge-release.apk` | `3eba070b89febfb744052c2c71b0c5f568b95a2115c14342015ecc0a99dc2d3b` |
| `OKVideoMac-0.9.7-build249-SHA256SUMS` | `b74c81a6fbd5ee379ba5563c2422a722be0bf163a36d0cff974b9024936bfbbd` |
| `OKVideoMac-0.9.7-build249-SOURCE_RELEASE_INDEX.json` | `e68299aa0bc55244049ffb4ffc0d7d1658dc33d64668d26098eb314cfcc9974c` |
| `OKVideoMac-0.9.7-build249-SOURCE_RELEASE_MANIFEST.json` | `411a28c01847614713cedd9a7ecf77df5c9d83bb6a4152d39edf3e8abe1cabbd` |
| `OKVideoMac-0.9.7-build249-licenses.tar.gz` | `1a4cb535d4f645591ffd8374374bca5ef1b90b019fb1c35311b0e7122b4abe09` |
| `OKVideoMac-0.9.7-build249-source.tar.gz` | `c8457d6d5b2d7750f789c572df8c42157ac2ae436dc5b410435ed2104a043c8d` |
| `OKVideoMac-0.9.7-build249-third-party-source.tar.gz` | `5170e782c8f1843ea63b7804726f0d6224d2e9d8ecf7eba32ddd8c9329ff43d6` |
| `OKVideoMac-0.9.7.dmg` | `46f546ebb68f6f3f7b8e41502c2f8d2930fb7671ba8b85fa45eaa20e42098a8f` |
| `OKVideoMac-0.9.7.dmg.sha256` | `3af27d8bbf407fee3842c61e965856c5d90a4f792d6d08303358795aeafcbea8` |
| `OKVideoMac-Android.cdx.json` | `d36c98b183c13813e54eac744ae59dbc85cf9d6180a8d972336dbae3e5e865cf` |
| `OKVideoMac-Android.spdx.json` | `f63bf12e7c2edcbf5c4c2fa053bc5cf8111d73f3cf0722184a39ff944e53094b` |
| `OKVideoMac-macOS.cdx.json` | `442d819564298635b4056ca183e77ec1f4d122057fb8c0257eb4588514754700` |
| `OKVideoMac-macOS.spdx.json` | `b609cb8577863deb76489223fb2631dce6acb16982a7fb41e7e909828d7e92d9` |
| `RELEASE_NOTES_0.9.7.md` | `c34f47a963b3901bc769b704158e0c1ba3594fdcf4cdcf3b26fdda88ed7f510b` |
| `THIRD_PARTY_NOTICES.md` | `b2a9164cf6ab14eef2f1ddfa1b80d7a8ef7d426c48374f459fdbcfda97e3725b` |
| `appcast.xml` | `38241457152fbdd7153b051b2fa02981bfca723d3a763ce5e0b774a3832285f3` |
