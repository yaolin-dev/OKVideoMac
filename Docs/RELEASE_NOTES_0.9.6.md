# OKVideoMac 0.9.6（Build 248）Release Notes

0.9.6 已正式发布。构建提交为 `bc8130951ea18c942f044b9862e09a580450c7c5`。见[正式验证](RELEASE_VALIDATION_0.9.6.md)。

支持 Apple Silicon 和 macOS 12.0 及以上。Android Bridge 沿用 0.3.81（93），既有自动更新及数据升级路径继续适用。

## 本轮改进

- 跨多次搜索及续页请求限制未结束的 Provider 工作，减少超时请求积压。
- 优先恢复本地配置和历史，再继续远程登录，确保启动期间的源切换有效，并改进历史删除和播放会话归属。
- 在后台打开数据库，延迟加载非活动数据，并为完成标记建立索引。
- 改善原生设置导航、搜索、滚动、源检查、备份和直播节目单操作。
- 增量统计直播预览缓存占用，区分起播、时间轴和实际可见帧诊断。
- 补充 59,289 个汉字码位的离线字幕回退字体，保留原 Noto 字体及字幕模式。
- 增加三步直播快速入门图，扩充正式发布回归测试。

补字字体来自 Plangothic P1 V2.9.5795，按 SIL OFL 1.1 分发，源码中包含输入及输出摘要、生成脚本和许可证。系统字体与 ASS 内嵌字体继续参与匹配。补字资源覆盖原有字体缺少的汉字，范围之外的字符仍取决于可用字体。播放器无需联网下载或安装系统字体。

搜索、缓存与启动的改进受 Provider 响应、账户授权及网络状况影响；实际外部服务的可用性需要对应环境验证。

## English summary

- Bound outstanding provider requests across successive searches and continuation pages.
- Restore local configuration and history before remote login, retain the selected source across asynchronous startup, and make history deletion and playback ownership consistent.
- Open the database off the main thread, defer inactive payloads, and index retained completion markers.
- Refine native settings navigation, filtering, scrolling, source inspection, backup and live guide controls.
- Track live-preview disk usage incrementally and separate startup, timeline and visible-frame diagnostics.
- Bundle 59,289 additional Han code points for offline subtitle fallback, preserving the original Noto font and existing subtitle modes.
- Add an illustrated three-step live-playback quick start and extend release regression checks.

[Release readiness](RELEASE_READINESS_0.9.6.md) · [Third-party notices](../OKVideoMac/THIRD_PARTY_NOTICES.md)
