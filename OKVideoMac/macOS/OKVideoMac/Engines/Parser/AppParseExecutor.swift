import Foundation
import OKVideoCore

final class AppParseExecutor: ParseExecutor {
    typealias JarResolver = (ParseConfiguration, String, String, [ParseConfiguration]) async throws -> JSONValue
    private let jsonExecutor: JSONParseExecutor
    private let jarResolver: JarResolver?
    private let baseURL: URL?
    private let mapMediaURL: (String) throws -> String
    private let sniffingPolicy: ConfigurationSniffingPolicy
    private let siteClick: String?
    private let timeout: TimeInterval
    private let snifferFactory: @MainActor () -> WebSnifferClient

    init(httpClient: HTTPClient, baseURL: URL? = nil, jarResolver: JarResolver? = nil,
         mapMediaURL: @escaping (String) throws -> String = { $0 },
         sniffingPolicy: ConfigurationSniffingPolicy = .init(), candidateValidator: ((URL) async -> Bool?)? = nil,
         siteClick: String? = nil, timeout: TimeInterval = 15,
         snifferFactory: (@MainActor () -> WebSnifferClient)? = nil) {
        jsonExecutor = JSONParseExecutor(httpClient: httpClient)
        self.jarResolver = jarResolver
        self.baseURL = baseURL
        self.mapMediaURL = mapMediaURL
        self.sniffingPolicy = sniffingPolicy
        self.siteClick = siteClick
        self.timeout = timeout.isFinite ? max(0.01, min(timeout, 60)) : 15
        self.snifferFactory = snifferFactory ?? {
            let sniffer = WKWebSniffer()
            sniffer.candidateValidator = candidateValidator
            return sniffer
        }
    }

    func supports(parser: ParseConfiguration) -> Bool {
        [0, 1, 4].contains(parser.type) || ([2, 3].contains(parser.type) && jarResolver != nil)
    }

    func resolve(
        parser: ParseConfiguration,
        inputURL: String,
        headers: HTTPHeaders
    ) async throws -> ParsedMedia {
        try await resolve(parser: parser, inputURL: inputURL, headers: headers, flag: "", allParsers: [])
    }

    func resolve(parser: ParseConfiguration, inputURL: String, headers: HTTPHeaders,
                 flag: String, allParsers: [ParseConfiguration]) async throws -> ParsedMedia {
        try await resolve(parser: parser, inputURL: inputURL, headers: headers,
                          flag: flag, allParsers: allParsers, clickScript: nil)
    }

    func resolve(parser: ParseConfiguration, inputURL: String, headers: HTTPHeaders,
                 flag: String, allParsers: [ParseConfiguration], clickScript: String?) async throws -> ParsedMedia {
        try Task.checkCancellation()
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let click = [siteClick, clickScript, parser.click].compactMap { $0 }.first { !$0.isEmpty }
        return try await withThrowingTaskGroup(of: ParsedMedia.self) { group in
            group.addTask {
                try await self.resolveScoped(parser: parser, inputURL: inputURL, headers: headers,
                    flag: flag, allParsers: allParsers, clickScript: click, deadline: deadline)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(self.timeout * 1_000_000_000))
                throw AppError.parsing("解析超时")
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            try Task.checkCancellation()
            return result
        }
    }

    private func resolveScoped(parser: ParseConfiguration, inputURL: String, headers: HTTPHeaders,
                               flag: String, allParsers: [ParseConfiguration], clickScript: String?,
                               deadline: TimeInterval) async throws -> ParsedMedia {
        try Task.checkCancellation()
        guard deadline > ProcessInfo.processInfo.systemUptime else { throw AppError.parsing("解析超时") }
        let parser = ConfigurationResourceResolver.parser(parser, baseURL: baseURL)
        let requestHeaders = parser.requestHeaders(fallback: headers)
        switch parser.type {
        case 2, 3:
            guard let jarResolver else { throw AppError.parsing("JAR 解析器需要当前配置的 spider 包和 Android 运行环境") }
            let value = try await jarResolver(parser, inputURL, flag,
                allParsers.map { ConfigurationResourceResolver.parser($0, baseURL: baseURL) })
            try Task.checkCancellation()
            var result = try SpiderResponseMapper.player(value,
                site: .init(key: "parser", name: parser.name, type: 3, api: "csp_Parser"))
            try NativePlaybackRequirements.validate(drm: result.drm)
            if !result.needsParsing, let finalURL = URL(string: result.url) {
                try NativePlaybackRequirements.validate(url: finalURL)
            }
            result.subtitleTracks = try result.subtitleTracks.map { track in
                var track = track
                if let url = URL(string: try mapMediaURL(track.url.absoluteString)) { track.url = url }
                return track
            }
            guard let url = URL(string: try mapMediaURL(result.url)),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  MediaURLClassifier.isSupportedAbsoluteMediaURL(url) else {
                throw AppError.parsing("JAR 解析器没有返回有效的媒体地址")
            }
            // ParseJob.checkResult replaces a JAR result's header set with
            // the selected parser/source headers before playback or sniffing.
            if result.needsParsing {
                var media = try await sniff(parser: .init(name: parser.name, type: 0, url: ""),
                    inputURL: url.absoluteString, headers: requestHeaders, clickScript: nil, deadline: deadline)
                media.subtitleTracks = result.subtitleTracks
                media.skipSegments = result.skipSegments
                media.timeshift = result.timeshift
                media.providerPositionMilliseconds = result.position
                media.format = result.format
                media.parserName = result.jxFrom
                media.drm = result.drm
                return media
            }
            return ParsedMedia(url: url, headers: requestHeaders, format: result.format,
                               subtitleTracks: result.subtitleTracks, skipSegments: result.skipSegments,
                               timeshift: result.timeshift, providerPositionMilliseconds: result.position,
                               parserName: result.jxFrom, drm: result.drm)
        case 4:
            let candidates = allParsers.filter {
                [0, 1].contains($0.type) && ($0.flags.isEmpty || $0.flags.contains(flag))
            }
            // Rolling concurrency: a slow third parser must not delay every
            // later candidate. The outer deadline covers the whole operation.
            return try await withThrowingTaskGroup(of: Result<ParsedMedia, Error>.self) { group in
                var next = 0
                var capabilityIssue: NativePlaybackRequirementError?
                func enqueue(_ item: ParseConfiguration) {
                    group.addTask {
                        do {
                            var result = try await self.resolveScoped(parser: item, inputURL: inputURL,
                                headers: [:], flag: flag, allParsers: [], clickScript: item.click, deadline: deadline)
                            result.parserName = result.parserName ?? item.name
                            return .success(result)
                        } catch {
                            try Task.checkCancellation()
                            return .failure(error)
                        }
                    }
                }
                defer { group.cancelAll() }
                while next < min(3, candidates.count) { enqueue(candidates[next]); next += 1 }
                while let result = try await group.next() {
                    try Task.checkCancellation()
                    switch result {
                    case .success(let media): return media
                    case .failure(let error):
                        if let issue = error as? NativePlaybackRequirementError { capabilityIssue = issue }
                    }
                    if next < candidates.count { enqueue(candidates[next]); next += 1 }
                }
                if let capabilityIssue { throw capabilityIssue }
                throw AppError.parsing("组合解析未找到可播放地址")
            }
        case 1:
            return try await jsonExecutor.resolve(
                parser: parser,
                inputURL: inputURL,
                headers: requestHeaders
            )
        case 0:
            return try await sniff(
                parser: parser,
                inputURL: inputURL,
                headers: requestHeaders,
                clickScript: clickScript,
                deadline: deadline
            )
        default:
            throw AppError.unsupported(L10n.string("parser.type.unsupported", fallback: "Parser %1$@ uses unsupported type %2$lld.", parser.name, parser.type))
        }
    }

    private func sniff(
        parser: ParseConfiguration,
        inputURL: String,
        headers: HTTPHeaders,
        clickScript: String?,
        deadline: TimeInterval
    ) async throws -> ParsedMedia {
        guard let pageURL = URL(string: parser.url + inputURL),
              ["http", "https"].contains(pageURL.scheme?.lowercased() ?? "") else {
            throw AppError.parsing(L10n.string("parser.url.invalid", fallback: "Web parser %@ generated an invalid URL.", parser.name))
        }
        let sniffer = await snifferFactory()
        try Task.checkCancellation()
        var request = WebSniffRequest(
            siteKey: "parser:\(parser.name)",
            url: pageURL,
            headers: headers,
            clickScript: clickScript,
            timeout: max(0.01, deadline - ProcessInfo.processInfo.systemUptime)
        )
        request.configurationPolicy = sniffingPolicy
        let media = try await withTaskCancellationHandler(
            operation: {
                try await sniffer.sniff(request)
            },
            onCancel: {
                Task { @MainActor in
                    sniffer.cancel()
                }
            }
        )
        return ParsedMedia(
            url: media.url,
            headers: headers.merging(media.headers)
        )
    }
}
