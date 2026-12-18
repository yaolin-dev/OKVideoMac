@testable import OKVideoMac
import Foundation
import CryptoKit
import OKVideoCore

struct FongMiRuntimeEndpoint: Equatable, Sendable {
    let url: URL
    let guestPort: Int
    let generation: String
    let processID: String
}

/// Runs an unmodified, digest-pinned upstream application inside the existing
/// owned Android runtime. Never probes or controls another emulator or ADB server.
actor FongMiCompanionRuntime {
    struct Context: Sendable {
        let generation: String
        let directory: URL
    }
    typealias Prepare = @Sendable () async throws -> Context
    typealias Command = @Sendable (String, [String], TimeInterval) async throws -> String
    static let package = "com.fongmi.android.tv"
    static let versionCode = 589
    static let apkSHA256 = "b9f76788103c25d1f2b1488bbda3ec52ebc31fb73a4a6e3a92329492ec12b1fd"
    static let downloadURL = URL(string: "https://github.com/FongMi/Release/releases/download/5.8.9/mobile-arm64_v8a.apk")!
    private let prepare: Prepare
    private let command: Command
    private let http: any HTTPClient
    private let androidUser: Int
    private var endpoint: FongMiRuntimeEndpoint?
    private var startup: (id: UUID, task: Task<FongMiRuntimeEndpoint, Error>)?

    init(prepare: @escaping Prepare, command: @escaping Command,
         http: any HTTPClient = URLSessionHTTPClient(), androidUser: Int = 0) {
        self.prepare = prepare
        self.command = command
        self.http = http
        self.androidUser = androidUser
    }

    func ensureReady() async throws -> FongMiRuntimeEndpoint {
        if let startup { return try await startup.task.value }
        let id = UUID()
        let task = Task { try await self.start(id: id) }
        startup = (id, task)
        defer { if startup?.id == id { startup = nil } }
        return try await task.value
    }

    /// Foreground activation is explicit and happens before invoking a UI
    /// operation. Background requests never steal focus from an open dialog.
    func foreground(_ expected: FongMiRuntimeEndpoint, resumeLifecycle: Bool = false) async throws {
        guard endpoint == expected else { throw CancellationError() }
        if resumeLifecycle {
            // Initializers may register ActivityLifecycleCallbacks after the
            // host was resumed. Deliver a real pause/resume on our owned device.
            _ = try await adb(expected, arguments: ["shell", "input", "keyevent", "3"])
        }
        _ = try await command(expected.generation,
            ["shell", "am", "start", "-W", "--user", String(androidUser), "-n",
             Self.package + "/.ui.activity.HomeActivity"], 15)
    }

    func adb(_ expected: FongMiRuntimeEndpoint, arguments: [String], timeout: TimeInterval = 5) async throws -> String {
        guard endpoint == expected else { throw CancellationError() }
        let result = try await command(expected.generation, arguments, timeout)
        guard endpoint == expected else { throw CancellationError() }
        return result
    }

    func stop(_ expected: FongMiRuntimeEndpoint) async throws {
        guard endpoint == expected else { return }
        let user = try await command(expected.generation, ["shell", "am", "get-current-user"], 5)
        guard user.trimmingCharacters(in: .whitespacesAndNewlines) == String(androidUser),
              try await processID(expected.generation) == expected.processID else { throw CancellationError() }
        _ = try await command(expected.generation,
            ["shell", "am", "force-stop", "--user", String(androidUser), Self.package], 10)
        await invalidate()
    }

    func invalidate() async {
        startup?.task.cancel()
        startup = nil
        let previous = endpoint
        endpoint = nil
        if let previous { await removeForward(previous.url.port!, generation: previous.generation) }
    }

    private func start(id: UUID) async throws -> FongMiRuntimeEndpoint {
        let context = try await prepare()
        try Task.checkCancellation()
        let user = try await command(context.generation, ["shell", "am", "get-current-user"], 5)
        guard user.trimmingCharacters(in: .whitespacesAndNewlines) == String(androidUser) else {
            throw AppError.spider("Android 当前用户已改变，请重启兼容环境后重试")
        }
        let pid = try await processID(context.generation)
        if let endpoint, endpoint.generation == context.generation,
           !pid.isEmpty, endpoint.processID == pid,
           await isOfficialServer(endpoint.url) {
            try Task.checkCancellation()
            guard startup?.id == id else { throw CancellationError() }
            return endpoint
        }
        if let old = endpoint {
            endpoint = nil
            await removeForward(old.url.port!, generation: old.generation)
        }
        if !(try await installedAPKMatches(context.generation)) {
            let apk = try await verifiedAPK(in: context.directory)
            try Task.checkCancellation()
            let result = try await command(context.generation,
                ["install", "--user", String(androidUser), "-r", apk.path], 90)
            guard result.contains("Success"), try await installedAPKMatches(context.generation) else {
                throw AppError.spider("FongMi 兼容引擎安装校验失败")
            }
        }
        // This permission only applies to the app in our owned emulator. It
        // prevents the first-launch notification prompt from hiding settings UI.
        _ = try? await command(context.generation,
            ["shell", "pm", "grant", "--user", String(androidUser), Self.package,
             "android.permission.POST_NOTIFICATIONS"], 5)
        _ = try await command(context.generation,
            ["shell", "am", "start", "--user", String(androidUser), "-n",
             Self.package + "/.ui.activity.HomeActivity"], 15)
        // Upstream selects the first free port. Our existing Bridge can own
        // both 9978 and 9979, so a fixed port is not an engine identity.
        for _ in 0..<4 {
            try Task.checkCancellation()
            for port in 9978..<9999 {
                try Task.checkCancellation()
                let output = try await command(context.generation,
                    ["forward", "tcp:0", "tcp:\(port)"], 5)
                guard let local = Int(output.trimmingCharacters(in: .whitespacesAndNewlines)),
                      (1...65535).contains(local),
                      let url = URL(string: "http://127.0.0.1:\(local)") else {
                    throw AppError.spider("无法建立兼容引擎的本机通道")
                }
                if !Task.isCancelled, await isOfficialServer(url) {
                    let actualPID = (try? await processID(context.generation)) ?? ""
                    guard !actualPID.isEmpty, !Task.isCancelled, startup?.id == id else {
                        await removeForward(local, generation: context.generation)
                        throw AppError.spider("兼容引擎进程已退出")
                    }
                    let value = FongMiRuntimeEndpoint(url: url, guestPort: port,
                        generation: context.generation, processID: actualPID)
                    endpoint = value
                    return value
                }
                await removeForward(local, generation: context.generation)
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        throw AppError.spider("FongMi 兼容引擎启动后未提供可用服务，请重试")
    }

    private func processID(_ generation: String) async throws -> String {
        let result = (try? await command(generation, ["shell", "pidof", Self.package], 5)) ?? ""
        let values = result.split(whereSeparator: { $0.isWhitespace }).compactMap { Int($0) }
        return values.sorted().map(String.init).joined(separator: " ")
    }

    private func installedAPKMatches(_ generation: String) async throws -> Bool {
        let result = (try? await command(generation,
            ["shell", "pm", "path", "--user", String(androidUser), Self.package], 10)) ?? ""
        let paths = result.split(separator: "\n").filter { $0.hasPrefix("package:") }
        guard paths.count == 1 else { return false }
        let path = String(paths[0].dropFirst(8)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/data/app/"), path.hasSuffix("/base.apk"),
              path.range(of: #"^[A-Za-z0-9_/+.=~\-]+$"#, options: .regularExpression) != nil else { return false }
        let digest = try await command(generation, ["shell", "sha256sum", path], 20)
        return digest.split(whereSeparator: { $0.isWhitespace }).first == Substring(Self.apkSHA256)
    }

    private func verifiedAPK(in directory: URL) async throws -> URL {
        let file = directory.appendingPathComponent("fongmi-5.8.9-arm64.apk")
        if let data = try? Data(contentsOf: file), Self.matchesAPK(data) { return file }
        let response = try await http.send(HTTPRequest(url: Self.downloadURL,
            timeout: 180, maximumResponseBytes: 64 * 1024 * 1024,
            earlyResponseLimitBytes: 64 * 1024 * 1024, maximumRedirects: 5, retryPolicy: .none))
        guard response.statusCode == 200, Self.matchesAPK(response.body) else {
            throw AppError.spider("FongMi 安装包下载或完整性校验失败")
        }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try response.body.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }

    static func matchesAPK(_ data: Data) -> Bool {
        data.count == 57_672_761 && SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == apkSHA256
    }

    private func isOfficialServer(_ url: URL) async -> Bool {
        do {
            let response = try await http.send(HTTPRequest(url: url.appendingPathComponent("remote/info"),
                timeout: 1, maximumResponseBytes: 64 * 1024, earlyResponseLimitBytes: 64 * 1024,
                maximumRedirects: 0, retryPolicy: .none))
            guard response.statusCode == 200,
                  let value = try? JSONDecoder().decode([String: JSONValue].self, from: response.body) else { return false }
            return value["versionCode"] == .integer(Int64(Self.versionCode))
                && value["variant"] == .string("mobile") && value["buildType"] == .string("release")
        } catch { return false }
    }

    private func removeForward(_ port: Int, generation: String) async {
        let command = command
        // The production command closure verifies runtime generation before
        // removal, including cleanup after cancellation.
        await Task.detached {
            _ = try? await command(generation, ["forward", "--remove", "tcp:\(port)"], 5)
        }.value
    }
}
