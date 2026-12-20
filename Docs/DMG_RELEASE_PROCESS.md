# DMG Release Process

0.9.7（Build 249）已发布，标签 `v0.9.7` 固定构建提交 `aa52fbfb8ecf96be69e3a7950cff7c7bac6569d4`。最终 DMG SHA-256 为 `46f546ebb68f6f3f7b8e41502c2f8d2930fb7671ba8b85fa45eaa20e42098a8f`。见[正式验证](RELEASE_VALIDATION_0.9.7.md)。

0.9.6（Build 248）已正式发布，标签 `v0.9.6` 固定构建提交 `bc8130951ea18c942f044b9862e09a580450c7c5`。最终 DMG SHA-256 为 `5b12820c70820896fd67714637be227da797b7e1dfe240e49a0cde6cce4581c4`。见[正式验证](RELEASE_VALIDATION_0.9.6.md)。

0.9.5（Build 247）已正式发布，标签 `v0.9.5` 固定构建提交 `72b6f25ae29540631beecd521bbe4c9849f6ea26`。最终 DMG SHA-256 为 `4c2c01d228355379ac9c036a98ad44df5b5c3e9218ca01e5381da4a29a4b8658`。见[正式验证](RELEASE_VALIDATION_0.9.5.md)。

0.9.4（Build 208）已正式发布，标签 `v0.9.4` 固定构建提交 `89455caa1e59fe8f798798b84374420fe0c65112`。最终 DMG SHA-256 为 `2d2ffd84375495c3ce9af815dae2f768b0ea50ece7247ea99b48af9cf4c80813`。见[正式验证](RELEASE_VALIDATION_0.9.4.md)。

0.9.3（Build 204）已正式发布，标签 `v0.9.3` 固定构建提交 `5b3c2206fd77af20a1a207b0219846928a27e1a7`。最终 DMG SHA-256 为 `3656ac54490df7cd6778022e3f7bd7b454b86b49fcbb4598abe5578588807181`。见[正式验证](RELEASE_VALIDATION_0.9.3.md)。

**2026-11-05：0.9.2 / Build 198 已正式发布。** 签名、公证 Accepted、staple、Gatekeeper、安装、准确提交 CI 及 16 项匿名公开下载均通过。完整结果与 SHA-256 见[正式验证](RELEASE_VALIDATION_0.9.2.md)；下方历史记录保留各自范围。

上一个正式版本为 0.9.2（Build 198），tag `v0.9.2` 固定 `2bee29fa0f33fb2bec2ccfc30c7c2191323140cc`。本轮撤回标签已按用户最终确认更新，16 项资产与公开下载全部一致；见[正式验证](RELEASE_VALIDATION_0.9.2.md)。

0.9.2（198）已从干净准确提交执行未修改的 `package-app.sh --mode distribution --notarize --crash-config FILE`。Apple **Accepted** `5f54c532-70f9-4a86-b3f4-1ee90dbdbc06`；公开 DMG SHA-256 `c16b3b9eae728e9d702e443aabbabc7b6f5a797e7b218e276e4589d90a11166e`。脚本对外层 DMG staple；只读盘内 App 验签与 Gatekeeper 通过，独立复制／安装 App 另行 staple 后验证。完整验证记录区分这两种票据载体。

## Published 0.9.1

历史正式版本为 0.9.1（Build 182），tag `v0.9.1` 固定 `e9acb58a0017dc9989de3bc4347d0c0ffd39be6c`。Apple Notarization **Accepted** `73ea0575-e9a1-4dc2-84b6-86962f0543ce`；DMG/App staple、签名、Gatekeeper、安装及 16 项公开资产校验通过。最终 DMG SHA-256 `4f751e26ed97e36444733202edd68817f66a9b4b424cc7e2266ddb2831626780`；见[正式验证](RELEASE_VALIDATION_0.9.1.md)。

## Published 0.9.0

历史正式版本为 0.9.0（Build 155），tag `v0.9.0` 固定 `4a69c5905cbb1717f86c84e7ac7f6b9d56956cdb`。通过现有干净 main distribution 流水线重建，Developer ID、38 项精确 Mach-O 清单／Hardened Runtime、Apple **Accepted** `433a4265-e3e9-4711-b25f-e82d9775ed03`、DMG／App staple、Gatekeeper、安装和全部 16 项草稿／公开资产下载核验均通过。DMG SHA-256 `e4aae1e3adb038ac48ff0a7228fab1c828977e1d23317fdbad85df8224dbc013`；见[正式验证](RELEASE_VALIDATION_0.9.0.md)。内部 ZIP 不作为公开下载，后续文档提交保留 tag 与已签名资产不变。

## Published 0.8.7

历史正式版本为 0.8.7（Build 140），tag 固定 `8208c1ea6db514cb35bbd32bbed8a15ade06cb03`。Developer ID、Hardened Runtime、Apple Accepted `7fdc4022-c334-4d22-b702-a71103687b49`、DMG／安装 App staple、Gatekeeper、安装和16项公开资产均通过。DMG SHA-256 `c7edf4f13db98098d5872e3bed04a611ef42c58e53167e46e9a4551fb5d34204`；见[正式验证](RELEASE_VALIDATION_0.8.7.md)。

## Published 0.8.6

历史公开版本为 0.8.6（Build139），DMG `8deb4d638740f3f3d6358f9789bb28955bc23a2b86bd83a2c93b184d833c3daf`；tag固定 `590a065d93116d341f94b925b46d8fed0d719744`，Apple Accepted `e6f34fba-656a-44e3-b416-e2a898371aae`。签名、公证、安装与16项公开资产通过；见[正式验证](RELEASE_VALIDATION_0.8.6.md)。

## 0.8.5 historical release

历史公开版本为 OKVideoMac 0.8.5（Build 138），正式下载 `OKVideoMac-0.8.5.dmg`。Tag `v0.8.5` 固定 `b7fd9026bfee95d2d815dbb39e985225c3004e67`；Apple Accepted `c2186e45-a3b1-4033-9cdc-dab09acc0801`，DMG SHA-256 `6b669d0cfd9d77bfcafafe3994193c3e8cd940b353595ba7b7b39d8f6bd0a8b8`。签名、公证、安装与 16 个公开资产通过；见[正式验证](RELEASE_VALIDATION_0.8.5.md)。

## 0.8.4 历史正式发布

历史公开版本为 OKVideoMac 0.8.4（Build 137），正式用户下载为 `OKVideoMac-0.8.4.dmg`。ZIP 仅为内部归档。

Tag `v0.8.4` 固定 `58e83d0aa29c7a7ffa9a00b15011875678395481`；Apple Notarization **Accepted**，Submission `3ac3de16-0c86-4166-b8bf-b81b4c9fa61e`。最终 DMG SHA-256：`7cfc00634a4d2159f5ed8342d02fbdf19fa6ebb06be16fbe08c81ea082d184c9`。签名、Hardened Runtime、staple、Gatekeeper、安装和 16 个公开资产验证通过；用户确认 macOS 27.0.1 实机正常。见[正式验证](RELEASE_VALIDATION_0.8.4.md)。

## 0.8.3 历史正式发布

历史公开版本为 OKVideoMac 0.8.3（Build 136），正式用户下载为 `OKVideoMac-0.8.3.dmg`。ZIP 仅为内部归档。

Tag `v0.8.3` 固定 `2d00518dbdf0eba6f91c60483d522fd10e7bee3d`；Apple notarization **Accepted**，Submission `105f049e-55f9-4c61-b365-e5dab1ab3f9f`。最终 DMG SHA-256：`4f5352fc717c7e514d7840ae4ce5394eb309291b309d6df97ea67f0b23bc3697`。签名、Hardened Runtime、staple、Gatekeeper、DMG/安装 smoke 和 16 个公开资产验证通过，见[正式验证](RELEASE_VALIDATION_0.8.3.md)。

## 0.8.2 历史正式发布

历史公开版本为 OKVideoMac 0.8.2（Build 135），正式用户下载为 `OKVideoMac-0.8.2.dmg`。ZIP 仅为内部归档。

Tag `v0.8.2` 固定 `42be0560a168a949d7f7b61e1c3837a8b4aab189`；Apple notarization `Accepted`，Submission：`a086cfe3-5803-45e1-b37b-b31889724c9d`。最终 DMG SHA-256：`65e214a912f7f764ce731e84cdd82adc3561bfab681896e3cbbf7b03db1428f3`。签名、staple、Gatekeeper、最终 DMG 与全新安装 smoke、16 个公开资产和旧版更新检测已通过；见[0.8.2 正式验证](RELEASE_VALIDATION_0.8.2.md)。

## 0.8.0 历史正式发布

OKVideoMac 0.8.0（Build 130）的正式用户下载格式固定为
`OKVideoMac-0.8.0.dmg`。ZIP 仅为内部归档，不是 GitHub Release 的主下载。

0.8.0（Build 130）已完成下方正式流水线并公开发布。Tag `v0.8.0` 固定
`b049b381db52b5bbbeec9cf58bf54a5bd50a4f39`；Apple notarization `Accepted`，Submission：
`bc1f6ef5-5d19-4888-91f9-dbf5737d865d`。最终 DMG SHA-256：
`f082a380ffb1d2d059f228e0b6f0d7b59424f80edff57e81230d2efe6496b97a`。
详见 [0.8.0 正式验证记录](RELEASE_VALIDATION_0.8.0.md)。

## 0.7.3 / Build 129 已完成验证

Tag `v0.7.3` 固定提交 `55ffa9d55faced404b20034d7cfe5bcfbc1be581`。
Developer ID、Apple notarization `Accepted`、Staple、Gatekeeper 与安装 smoke 均已完成。
Submission：`133c1043-d3b8-429a-b502-6dc586de6ab9`。最终 DMG SHA-256：
`9cf6c79f9c6d4a8bc7e37e72612e3debc98ca22ffffc3e5e9084c61efe42dbfc`。
此状态据 [GitHub Release](https://github.com/yaolin-dev/OKVideoMac/releases/tag/v0.7.3) 补录。

## 0.6.1 / Build 101 已完成验证 / Verified release

Tag `v0.6.1` 固定提交 `25155f52fb8c416f3245c9a829a93175dec9857b`。正式 DMG 已通过
Developer ID、Apple notarization `Accepted`、Staple、Gatekeeper 与安装 smoke。
Submission：`6da1497c-d7c2-4e0f-b19c-3498e244ffa2`。
最终 DMG SHA-256：`3fcaa402e434298a9fa224c9c4d8f3530be71278c4f0d99629dad40cc6a619f5`。
详细结果见 [0.6.1 验证记录](RELEASE_VALIDATION_0.6.1.md)。

The 0.6.1 DMG passed Developer ID signing, Apple notarization, stapling, Gatekeeper
and installation smoke tests. The tag pins the release commit above. Later documentation
updates preserve the signed binary, tag and build-time source/notes snapshots.

## 复用现有凭据 / Reuse existing credentials

先只读核对既有 Developer ID 和 `OKVideoMac-Notary`。工具沙箱内查询可能返回假阴性；
在判断凭据缺失或要求重新输入前，须在获准的宿主上下文复核。0.7.3 与 0.8.0 的正式
发布均直接复用已可用的同一签名身份与公证 profile，未重新导入证书或修改钥匙串。
只有确认缺少可用签名身份、确需从备份导入时，才执行下方临时专用钥匙串流程。

Check the existing identity/profile in the authorized host context before importing
anything; sandbox-only checks can return false negatives. The 0.7.3 and 0.8.0
releases reused the available signing identity and notary profile. The temporary
keychain procedure below applies only when a certificate backup must be imported.

## 临时专用钥匙串 / Temporary dedicated keychain

1. 只读核对既有证书备份与此前发布证书身份，保存原 keychain search list 和 default。
2. 在临时目录创建本次发布专用 keychain，使用随机密码，不改变默认 keychain。
3. 将既有 `.p12` 仅导入该临时 keychain；通过本机安全界面取得密码，禁止放入聊天、
   命令参数、脚本、日志或仓库。核对 Developer ID Application 身份和证书指纹。
4. 仅对该 keychain 配置 codesign 所需的 key partition access。本次签名如需把它加入
   search list，保留其他条目并设置成功、失败及中断均执行的清理。
5. 复用 `OKVideoMac-Notary`；不重新创建证书或 notary credentials，不向
   login/default/system 导入证书或私钥。按下方 distribution 流程完成所有门禁。
6. 结束时恢复原 search list、删除临时 keychain，并复核 default 与 search list。
   清理失败必须明确报告，不能宣称已恢复完成。

Import the existing signing certificate only into a temporary dedicated keychain.
Capture the original search list/default first, use local secure password entry,
verify certificate identity, and grant codesign partition access only there. Keep
the default keychain unchanged. If the temporary keychain is added to the search
list, restore the original list on success, failure or interruption, delete the
temporary keychain and verify cleanup. Reuse `OKVideoMac-Notary`; do not create
certificates/profiles or import into login/default/system keychains.

Apple 时间戳服务的明确瞬时错误允许有上限重试；不得移除 `--timestamp` 或忽略签名错误。
Bounded retries may handle explicit transient timestamp-service failures; timestamp
requirements and all other signing errors must remain enforced.

## Pipeline

`OKVideoMac/macOS/OKVideoMac/Scripts/package-app.sh` 必须从干净 Git commit
执行，并按固定顺序完成：

1. Release / arm64 / macOS 12.0 构建；
2. 复制并规范化全部嵌套 Mach-O 与 Android Bridge APK；
3. 从内到外进行 Developer ID signing，并验证 Hardened Runtime、entitlements、
   架构、deployment target 和动态依赖闭包；
4. 生成并嵌入 source-side index、许可证、provenance 和四份 SBOM；
5. 创建只含 `OKVideoMac.app` 与 `Applications -> /Applications` 的 UDZO DMG；
6. 使用同一 Developer ID Application identity 签名 DMG；
7. 只读挂载 DMG，验证布局、版本、Build、App 签名和内嵌 source index；
8. 使用 `notarytool` 提交最终 DMG，并要求结果严格为 `Accepted`；
9. staple DMG、执行 `stapler validate`，再验证 DMG 与盘内 App 的 Gatekeeper；
10. 保留现有 ZIP 内嵌 source index / APK 的 identity 校验，把 ZIP 作为内部
    archive carrier；再将最终 DMG、源码归档、SBOM、notices、APK 和 manifest
    通过外层哈希绑定进统一 SHA256SUMS。

无凭据时允许执行 Developer ID signed 预发布 DMG 验证，但不得宣称 Apple 公证、
staple 或 Gatekeeper 已完成。凭据只通过 Keychain profile 提供，不进入脚本、
仓库、日志或发布资产。

```sh
export DEVELOPER_ID_APPLICATION='Developer ID Application: Name (TEAMID)'
export OKVIDEOMAC_NOTARY_PROFILE='OKVideoMac-Notary'
OKVideoMac/macOS/OKVideoMac/Scripts/package-app.sh \
  --mode distribution \
  --notarize
```

## 预发布与正式发布边界

分支上的预发布 DMG 仅用于确认流水线。开发分支以不重写历史的 merge 或可审计的
fast-forward 进入 `main` 后，必须从 `main` 的 exact release commit 重新构建
App、DMG、source release、SBOM 和 checksums，完成公证与安装 smoke test 后才
允许创建该版本的正式 tag。不得把分支预发布 DMG 直接复用为正式发布资产。

## 0.4.0 历史正式发布记录

- exact commit：`f93d74fed86e3e2ffcfa4888c521a10f8e3e86f3`
- tag：`v0.4.0`
- DMG：`OKVideoMac-0.4.0.dmg`
- DMG SHA-256：`60b2eebc607be9cc21c8207c913b09544546f5b6b843db801873651ceaf427ea`
- notarytool profile：`OKVideoMac-Notary`
- notarization submission：`d9db5bae-1ae9-4d0d-9e63-3ca378235e6a`
- 结果：`Accepted`；staple、`stapler validate`、盘内 App Gatekeeper 与干净安装
  smoke test 均通过

该资产已作为非 Draft、非 Prerelease 的 GitHub Release 发布。后续文档 commit
不会重写、重签或重新公证这份不可变的 0.4.0 DMG。

## 0.8.1 stable updater additions

0.8.1 (Build 134) uses the same clean-main-commit, Developer ID, Accepted, staple
and Gatekeeper gates above. The production updater configuration is tracked in
`Supporting/StableUpdateConfiguration.plist`; local/unconfigured feeds fail the
distribution bundle gate. After final DMG stapling, the pipeline generates and
verifies `appcast.xml` with the pinned official Sparkle tools and the dedicated
Keychain account. It is included in the outer manifest/checksums and published
with the existing 15 assets. ZIP remains internal. See [automatic updates](AUTOMATIC_UPDATES.md).

If notary preflight fails, retain Apple's actual diagnostic. Do not infer missing
credentials from an agreement-related HTTP 403 or bypass the Accepted requirement.
