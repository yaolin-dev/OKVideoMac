# OKVideoMac 0.9.7（Build 249）Release Notes

0.9.7 已正式发布，构建提交为 `aa52fbfb8ecf96be69e3a7950cff7c7bac6569d4`。见[正式验证](RELEASE_VALIDATION_0.9.7.md)。

[直播回放与时移](../OKVideoMac/macOS/OKVideoMac/Docs/LIVE_CATCHUP.md)和[运行时兼容性](../OKVideoMac/macOS/OKVideoMac/Docs/COMPATIBILITY.md)已同步说明既有能力。多项或动态直播请从所属点播配置导入。本次没有改变直播协议。

本版改善搜索结果和首页海报墙的稳定性，适用于 Apple Silicon、macOS 12.0 及以上。Android Bridge 沿用 0.3.81（93）。

## 本轮改进

- 搜索过程中，新结果追加到已显示的影片之后。搜索结束时，仍停留在顶部的列表会按所选规则排序。向下浏览时保留阅读顺序。
- 点击海报时按鼠标按下时的影片处理。结果重排不会误开另一部影片，拖出卡片或目标已移除时会取消点击。
- 已加载的海报在相同请求下继续显示。调整窗口大小时，原图保留到新的分辨率准备就绪。
- 启动时只恢复一次本地首页。选择电影、电视剧等分类后，后台刷新会保留仍有效的选择。相同查询继续使用已加载的分页、筛选和滚动位置。
- 普通远程 JSON 配置只改变空白或对象字段顺序时，不再重建站点。地址、参数或站点顺序改变时仍会更新。

如果配置移除当前站点或分类，应用会按可用内容选择新的入口。切换站点、账户或配置后不沿用失效的查询。新海报首次显示仍取决于数据源和网络响应。

## English summary

- Keep visible posters in place while search results arrive. Apply the selected ranking at completion if the reader is still at the top.
- Resolve a click against the film under the pointer at mouse-down, even if ranking changes before release. Cancel the click if the film disappears or the pointer leaves the card.
- Keep loaded artwork on repeated updates and while a different resolution of the same image loads.
- Restore Home once at startup. Keep a valid category selection during background refresh and preserve filters, loaded pages and scroll position for the same query.
- Ignore whitespace and object key order in ordinary remote JSON refreshes. Changes to endpoints, parameters and site ordering still take effect.

If a site or category disappears, Home falls back to available content. Initial poster loading still depends on the provider and network. Requires Apple Silicon and macOS 12.0 or later.
