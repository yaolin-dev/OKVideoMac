# OKVideoMac 0.9.5（Build 247）正式发布验证记录

[GitHub Release](https://github.com/yaolin-dev/OKVideoMac/releases/tag/v0.9.5)，标签 `v0.9.5` 指向构建提交 `72b6f25ae29540631beecd521bbe4c9849f6ea26`。本版适用于 Apple Silicon / macOS 12.0+。对应源码与发布说明快照由发布资产保留。

| 验证 | 结果 |
| --- | --- |
| Core Debug / Release | 各 1,374 项通过、29 项既有允许跳过、零失败 |
| App Release | 239 项关键流程及 7 项额外网页恢复测试通过 |
| 播放与脚本专项 | 348 项通过，含 196 项 Node 相关验证 |
| 真实媒体 | 17 项完整本地合成媒体流程通过 |
| Node、Android | Node 89 项、Android 234 项 JVM、3 项 APK 清单通过 |
| 审计与静态检查 | 93 项签名 APK 与源码审计、51 项 CI 检查、15 项崩溃配置、7 项符号检查通过 |
| HLS | 37 组分片恢复及错误上限验证、10 组 fMP4 检查 |
| 升级 | 从 208、246 的独立合成数据升级、重开及备份恢复通过 |
| 托管 CI | [构建提交的 CI](https://github.com/yaolin-dev/OKVideoMac/actions/runs/50297045592)全部七项成功 |
| Developer ID | App 和 DMG 验签、38 个 Mach-O Hardened Runtime 验证通过 |
| Apple Notarization | **Accepted**，提交 `f132e5d1-ebe1-4bc7-9e1b-19591fa4786b` |
| Staple / Gatekeeper | DMG 和独立 App 装订、验证、只读挂载、Gatekeeper 与隔离启动通过 |
| 公开资产 | 16 项本机、GitHub 服务器和匿名下载 SHA-256 一致，公开 DMG 的签名、公证、Gatekeeper 与更新清单签名复验通过 |

[Issue #14](https://github.com/yaolin-dev/OKVideoMac/issues/14) 已回复画面比例和配置兼容改进，等待报告者验证具体配置。[PR #15](https://github.com/yaolin-dev/OKVideoMac/pull/15) 的修复经过适配后发布，贡献记录见提交 [411e8ed](https://github.com/yaolin-dev/OKVideoMac/commit/411e8ed)，原 PR 已关闭。实际数据源、账号和外部服务可用性未在合成验收中验证。主程序和两个辅助程序的 dSYM 已归档核对，第三方映像符号覆盖及后台符号化尚有缺口。与 Build 208 相同的两项原生源码归档来源例外仍记录于 source index。

| 文件 | SHA-256 |
| --- | --- |
| `OKVideoMac-0.9.5-AndroidDexBridge-release.apk` | `ece060eac3f33bb52374baa8f067c3eddb31593647a6a7faa66ed73b1949ff5a` |
| `OKVideoMac-0.9.5-build247-SHA256SUMS` | `36cc3cfaa689419abf4dd6fa2c76f702487257215dcf6ac69ce53e7912928ca2` |
| `OKVideoMac-0.9.5-build247-SOURCE_RELEASE_INDEX.json` | `17c08c91ff4940858c37404f1fcacf4f285ecc2d7d14d7406b2374067da6738e` |
| `OKVideoMac-0.9.5-build247-SOURCE_RELEASE_MANIFEST.json` | `ff0307858d411191513d0e880de3b4cdc4e0d3453f184db7fda92aa70d3a73d8` |
| `OKVideoMac-0.9.5-build247-licenses.tar.gz` | `a09d2e5094c0564e40237898867dce69a36fd76bd68a277ba0403797de09360a` |
| `OKVideoMac-0.9.5-build247-source.tar.gz` | `c439923a2630e549b61dfb24813043e075b8275382f780dbd5a9443d784de536` |
| `OKVideoMac-0.9.5-build247-third-party-source.tar.gz` | `4caaa1a87ad1a7d4f2433e354fabab7e6d9ef95264cd10ee3dbabe95dd205b24` |
| `OKVideoMac-0.9.5.dmg` | `4c2c01d228355379ac9c036a98ad44df5b5c3e9218ca01e5381da4a29a4b8658` |
| `OKVideoMac-0.9.5.dmg.sha256` | `140cdc67ad161b532c1457174c6c479572751546bc799ab94cc590e5425ad3b9` |
| `OKVideoMac-Android.cdx.json` | `97aca94d58dcd62dc6baec3859082acaaec8177f8f6265753e75bc4784416fb8` |
| `OKVideoMac-Android.spdx.json` | `7fb8aa239a133fcd5db433e5bcad4e18468c5db4c599ac5ad5d8978a9ab9e1f6` |
| `OKVideoMac-macOS.cdx.json` | `5b6a5b7f042f1ad04f7a8de5cffbefc02c1421fe783ab3397a4bf234bdc67e07` |
| `OKVideoMac-macOS.spdx.json` | `4f891a69b6b8a3e50f4d39ff8722adfb66dea5e490d8a564e42e07b3e73458e5` |
| `RELEASE_NOTES_0.9.5.md` | `b55f53368a53d06f7a849c73360242f568da77cce3ac2de1dcd63bc4f021f95b` |
| `THIRD_PARTY_NOTICES.md` | `30a1d85f75d9a033bb821f98ddad5c19386c35b943574056eaba4d4a629c396f` |
| `appcast.xml` | `f89e2dc7ca041ce49e811b9fdb82c1ddeea52982b5439f9ef9051c63aa919ecf` |
