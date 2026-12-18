# OKVideoMac 0.9.5（Build 247）Release Notes

0.9.5 已正式发布，支持 Apple Silicon、macOS 12.0 及以上。对应构建提交为 `72b6f25ae29540631beecd521bbe4c9849f6ea26`。见[正式验证记录](RELEASE_VALIDATION_0.9.5.md)。

## 播放与操作

- HLS 点播遇到短时服务错误或分片中断时，尝试恢复同一分片。明文和 AES-128 分片共用各自分片内的重试额度。对缺少长度的明文响应增加中断处理。持续故障、无法识别的提前结束或服务端拒绝仍可能造成播放中断。
- 感谢 @alamo68 的 [PR #15](https://github.com/yaolin-dev/OKVideoMac/pull/15)。本版移植了分片恢复、缓冲和起播定位改动，并补充累计重试限制和无长度明文场景。
- 验证部分 MP4、Matroska 代理响应的范围与文件尾。连续拖动以最后一次为准，保留暂停意图，避免失败跳转覆盖历史。文件未返回可用地址时可手动重试。
- 播放器提供「适应窗口」和「裁剪填满」，保持视频原有宽高比。配置导入兼容 JSON 注释和尾随逗号等部分常见写法，改进错误诊断与网页交互。外部服务的状态、登录和额外授权仍会影响结果。见 [Issue #14](https://github.com/yaolin-dev/OKVideoMac/issues/14)。

## 脚本和运行环境

- Node 支持一层带固定模块信息的 HTTPS 转发，保留旧式直接加载和配置写法。静态解析部分打包工具导出的配套配置，继续检查长度、摘要、签名策略和缓存一致性。动态代码生成的配置及任意多层加载不在支持范围内。
- Java 站点使用标准 Android 引擎，AndroidDexBridge 更新至 0.3.81（93）。同步 QuickJS、Python 运行时的构建输入及来源记录。
- 对比 208，Android 清单新增网络和 Wi-Fi 状态查询（`ACCESS_NETWORK_STATE`、`ACCESS_WIFI_STATE`）及旧式外部存储读写声明（`READ_EXTERNAL_STORAGE`、`WRITE_EXTERNAL_STORAGE`）。实际授权由 Android 系统决定，未声明所有文件访问权限。请只使用可信配置和插件。

## English summary

This release adds bounded recovery for interrupted HLS video on demand, improves seek and resume handling, and supports a verified secondary Node module with statically parsed configuration. Legacy scripts remain supported. The Android bridge adds network and Wi-Fi state declarations and legacy storage permissions. Compatibility depends on the provider and Android permissions.

[发布检查](RELEASE_READINESS_0.9.5.md) · [依赖与许可](../OKVideoMac/THIRD_PARTY_NOTICES.md)
