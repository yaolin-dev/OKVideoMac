import SwiftUI
import OKVideoCore
import OKVideoPersistence

struct SourceNetworkSettings: View {
    @EnvironmentObject private var state: AppState
    let record: StoredConfiguration
    let onBack: () -> Void
    @State private var selection = ConfigurationNetworkSelection()
    @State private var configuration: FongMiConfiguration?
    @State private var capturedRecord: StoredConfiguration?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("源网络设置").font(.title2.bold())
            Text(record.name).foregroundColor(.secondary)
            if let configuration {
                Picker("DNS", selection: $selection.dohURL) {
                    Text("系统 DNS").tag(String?.none)
                    if let selected = selection.dohURL, !configuration.doh.contains(where: { $0.url == selected }) {
                        Text("原选择已被源移除，请重新选择").tag(String?.some(selected))
                    }
                    ForEach(Array(configuration.doh.enumerated()), id: \.offset) { index, item in
                        Text(item.name.isEmpty ? "源 DNS \(index + 1)" : item.name).tag(String?.some(item.url))
                    }
                }
                Toggle("使用此源提供的代理规则", isOn: $selection.useConfiguredProxies)
                    .toggleStyle(.switch)
                    .disabled(configuration.proxy.isEmpty && !selection.useConfiguredProxies)
                Text("此源包含 \(configuration.proxy.count) 组代理规则。网络选项只保存在本机，不修改源文件。")
                    .font(.caption).foregroundColor(.secondary)
            }
            Text("适用于此源的内容请求、脚本下载和媒体加载；Node 的标准 HTTP 请求也使用此设置。")
                .font(.callout).foregroundColor(.secondary)
            Text("保存后，新请求使用新设置，正在播放的内容沿用原设置。部分源在切换网络后可能需要重新登录。")
                .font(.caption).foregroundColor(.secondary)
            if let message { Text(message).foregroundColor(.red).textSelection(.enabled) }
            Spacer(minLength: 8)
            HStack {
                Button("返回", action: onBack)
                Spacer()
                Button("保存") {
                    do {
                        guard let capturedRecord else { return }
                        try state.saveSourceNetworkSelection(selection, record: capturedRecord)
                        onBack()
                    } catch { message = RuntimeUserFacingMessageMapper.message(for: error) }
                }.keyboardShortcut(.defaultAction).disabled(configuration == nil)
            }
        }.padding(22)
        .onAppear {
            guard capturedRecord == nil else { return }
            capturedRecord = record
            do {
                configuration = try state.activeNetworkConfiguration(for: record)
                selection = try state.sourceNetworkSelection(for: record.id)
            } catch { message = RuntimeUserFacingMessageMapper.message(for: error) }
        }
    }
}
