import XCTest
import CFNetwork
import OKVideoCore
@testable import OKVideoMac

final class MediaProxyPreferenceTests: XCTestCase {
    private func media(_ address: String) -> ResolvedMedia {
        ResolvedMedia(url: URL(string: address)!, headers: [:], siteKey: "fixture", sourceName: "Quark", episodeName: "Film")
    }
    private let settings: [String: Any] = ["HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 8911,
        "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 8912, "ExceptionsList": ["*.local", "169.254/16"]]

    func testOffIsExplicitAndSystemHTTPAndHTTPSAreSelectedSeparately() throws {
        for address in ["http://video.example/a.mp4", "https://video.example/a.m3u8"] {
            let off = MediaPlaybackNetworkPlan.make(media: media(address), enabled: false, settings: settings)
            XCTAssertEqual(off.decision, .direct); XCTAssertEqual(off.route, .direct)
            XCTAssertEqual(off.decision?.mpvOptions.first(where: { $0.0 == "stream-lavf-o" })?.1, "http_proxy=")
            let on = MediaPlaybackNetworkPlan.make(media: media(address), enabled: true, settings: settings)
            XCTAssertEqual(on.route, .systemProxy)
            XCTAssertEqual(on.decision, .httpProxy(URL(string: address.hasPrefix("https") ? "http://127.0.0.1:8912" : "http://127.0.0.1:8911")!))
        }
        XCTAssertEqual(MediaPlaybackNetworkPlan.make(media: media("https://video.example/a"), enabled: true, settings: [:]).route, .direct)
        XCTAssertEqual(MediaPlaybackNetworkPlan.make(media: media("http://video.local/a"), enabled: true, settings: settings).route, .direct)
    }
    func testLocalRelayIsNeverReportedAsRemoteDirectAndControlHeaderCannotLeak() throws {
        let remote = media("https://video.example/a.mp4")
        let header = MediaPlaybackNetworkPlan.bridgeHeader
        XCTAssertNil(MediaPlaybackNetworkPlan.make(media: remote, enabled: false, settings: settings).headers([header: "provider-injected"])[header])
        let local = media("http://127.0.0.1:19978/proxy/media/fixture")
        let plan = MediaPlaybackNetworkPlan.make(media: local, enabled: true, settings: settings)
        XCTAssertEqual(plan.decision, .direct); XCTAssertEqual(plan.route, .providerManaged)
        XCTAssertNil(plan.headers(["Cookie": "SESSION", header: "untrusted"])[header])
        let encoded = try XCTUnwrap(plan.bridgePolicy)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(Data(base64Encoded: encoded))) as? [String: Any])
        XCTAssertEqual((object["http"] as? [String: Any])?["host"] as? String, "10.0.2.2")
        XCTAssertEqual((object["https"] as? [String: Any])?["port"] as? Int, 8912)
        XCTAssertEqual(plan.headers(["Cookie": "SESSION"])["Cookie"], "SESSION")
        XCTAssertFalse(encoded.contains("SESSION"))
        let catpaw = MediaPlaybackNetworkPlan.make(media: media("http://127.0.0.1:34567/proxy"), enabled: false, settings: [:])
        XCTAssertEqual(catpaw.route, .providerManaged); XCTAssertNil(catpaw.bridgePolicy)
    }
    func testUnsupportedTypesCannotSilentlyFallBackAndFileProtocolsAreUnaffected() throws {
        let unsupported: [[String: Any]] = [["ProxyAutoConfigEnable": 1], ["SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": 9999]]
        for config in unsupported {
            let on = MediaPlaybackNetworkPlan.make(media: media("https://video.example/a"), enabled: true, settings: config)
            XCTAssertEqual(on.route, .unsupportedProxy); XCTAssertThrowsError(try on.validate())
            XCTAssertNoThrow(try MediaPlaybackNetworkPlan.make(media: media("https://video.example/a"), enabled: false, settings: config).validate())
        }
        XCTAssertEqual(MediaPlaybackNetworkPlan.make(media: media("file:///tmp/movie.mp4"), enabled: true, settings: settings).route, .localFile)
        XCTAssertEqual(MediaPlaybackNetworkPlan.make(media: media("rtsp://video.example/live"), enabled: true, settings: settings).route, .otherProtocol)
    }
    func testSnapshotKeepsIntentAndBridgeUsesSelectedRemoteOrigin() throws {
        var enabled = true
        let first = MediaPlaybackNetworkPlan.make(media: media("https://video.example/a"), enabled: enabled, settings: settings)
        enabled = false
        let next = MediaPlaybackNetworkPlan.make(media: media("https://video.example/a"), enabled: enabled, settings: settings)
        XCTAssertEqual(first.enabled, true); XCTAssertEqual(first.route, .systemProxy)
        XCTAssertEqual(next.enabled, false); XCTAssertEqual(next.route, .direct)
        let relay = media("http://127.0.0.1:19978/v1/media?url=https%3A%2F%2Fvideo.example%2Fa")
        let bridged = MediaPlaybackNetworkPlan.make(media: relay, enabled: true, settings: settings)
        XCTAssertEqual(bridged.route, .systemProxy); XCTAssertEqual(bridged.decision, .direct)
        let off = MediaPlaybackNetworkPlan.make(media: relay, enabled: false, settings: settings)
        let data = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(off.bridgePolicy)))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["enabled"] as? Bool, false); XCTAssertNil(object["http"])
    }
    func testBridgePreparationPinsAnIndependentCapabilityWithoutMediaHeaders() async throws {
        let original = media("http://127.0.0.1:19978/v1/media?url=https%3A%2F%2Fvideo.example%2Fa")
        let plan = MediaPlaybackNetworkPlan.make(media: original, enabled: true, settings: settings)
        let prepared = try await MediaBridgeNetworkPreparation.prepare(original, plan: plan) { request in
            XCTAssertEqual(request.url?.path, "/v1/media-network")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertNil(request.value(forHTTPHeaderField: MediaPlaybackNetworkPlan.bridgeHeader))
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual(body["url"] as? String, original.url.absoluteString)
            XCTAssertEqual(body["policy"] as? String, plan.bridgePolicy)
            XCTAssertEqual(body["cancelOnDisconnect"] as? Bool, true)
            return (Data(#"{"ok":true,"path":"/proxy/media/12345678-1234-1234-1234-123456789abc"}"#.utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
        XCTAssertNotEqual(prepared.url, original.url)
        XCTAssertEqual(prepared.mediaProxyPreference, true)
        XCTAssertEqual(prepared.mediaNetworkRouteOverride, .systemProxy)
        XCTAssertEqual(MediaPlaybackNetworkPlan.make(media: prepared, enabled: true, settings: settings).route, .systemProxy)
        XCTAssertTrue(prepared.headers.dictionary.isEmpty)
        do {
            _ = try await MediaBridgeNetworkPreparation.prepare(original, plan: plan) { request in
                (Data(#"{"ok":true,"path":"https://remote.example/unsafe"}"#.utf8),
                 HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            XCTFail("A control response must not replace playback with a remote URL")
        } catch { XCTAssertTrue(error is AppError) }
    }

    func testSourceScopeRoutesRemoteMediaAndPreservesExistingSystemProxyFallback() async throws {
        var original = media("https://video.example/master.m3u8")
        original.sourceRequestContext = .init(configurationID: "fixture", hosts: ["video.example=192.0.2.1"], networkPolicy: .system)
        let plan = MediaPlaybackNetworkPlan.make(media: original, enabled: true, settings: settings)
        XCTAssertEqual(plan.route, .providerManaged); XCTAssertEqual(plan.decision, .direct)
        let policy = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(Data(base64Encoded: XCTUnwrap(plan.bridgePolicy)))) as? [String: Any])
        XCTAssertEqual((policy["https"] as? [String: Any])?["port"] as? Int, 8912)
        let token = UUID().uuidString
        let endpoint = URL(string: "http://127.0.0.1:19978/v1/source-network/" + token)!
        let prepared = try await MediaBridgeNetworkPreparation.prepare(original, plan: plan, sourceEndpoint: endpoint) { request in
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual(body["sourceNetworkToken"] as? String, token)
            XCTAssertEqual(body["url"] as? String, "https://video.example/master.m3u8")
            XCTAssertFalse((body["headers"] as? [String: String] ?? [:]).keys.contains { $0.hasPrefix("X-OKVideo-") })
            return (Data(#"{"ok":true,"path":"/proxy/media/12345678-1234-1234-1234-123456789abc"}"#.utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
        XCTAssertEqual(prepared.sourceRequestContext, original.sourceRequestContext)
        XCTAssertEqual(prepared.url.host, "127.0.0.1")
        XCTAssertEqual(original.url.host, "video.example")
    }
    func testExternalSubtitlesRetainMetadataAndPolicyWithoutCrossOriginSecrets() async throws {
        var original = media("https://video.example/movie.mkv")
        original.headers = ["Authorization": "Bearer fixture", "Cookie": "fixture=secret", "User-Agent": "Fixture"]
        original.sourceRequestContext = .init(configurationID: "fixture", hosts: ["video.example=192.0.2.1"], networkPolicy: .system)
        original.subtitleTracks = [
            .init(url: URL(string: "https://video.example/sub.srt")!, name: "Original", language: "en"),
            .init(url: URL(string: "https://subtitles.example/sub.srt")!, name: "Translation", language: "zh"),
            .init(url: URL(fileURLWithPath: "/tmp/fixture.srt"), name: "Local", language: "fr")]
        let originalURL = original.url
        let prepared = try await MediaBridgeNetworkPreparation.prepare(original,
            plan: .make(media: original, enabled: false, settings: [:]),
            sourceEndpoint: URL(string: "http://127.0.0.1:19978/v1/source-network/" + UUID().uuidString)!) { request in
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
                let url = try XCTUnwrap(URL(string: XCTUnwrap(body["url"] as? String)))
                let headers = HTTPHeaders(body["headers"] as? [String: String] ?? [:])
                XCTAssertNotNil(body["sourceNetworkToken"])
                if url.host == originalURL.host {
                    XCTAssertEqual(headers["Authorization"], "Bearer fixture"); XCTAssertEqual(headers["Cookie"], "fixture=secret")
                } else { XCTAssertNil(headers["Authorization"]); XCTAssertNil(headers["Cookie"]) }
                XCTAssertEqual(headers["User-Agent"], "Fixture")
                return (Data(("{\"ok\":true,\"path\":\"/proxy/media/" + UUID().uuidString + "\"}").utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        XCTAssertEqual(prepared.subtitleTracks.map(\.name), original.subtitleTracks.map(\.name))
        XCTAssertEqual(prepared.subtitleTracks.map(\.language), original.subtitleTracks.map(\.language))
        XCTAssertEqual(prepared.subtitleTracks[0].url.host, "127.0.0.1")
        XCTAssertEqual(prepared.subtitleTracks[1].url.host, "127.0.0.1")
        XCTAssertNotEqual(prepared.subtitleTracks[0].url, prepared.subtitleTracks[1].url)
        XCTAssertEqual(prepared.subtitleTracks[2].url, original.subtitleTracks[2].url)
    }
    func testSourceScopeDoesNotWrapNodeControlLocalFileOrNonHTTPTransport() async throws {
        for address in ["http://127.0.0.1:34567/proxy", "file:///tmp/fixture.mp4", "rtsp://video.example/live"] {
            var original = media(address)
            original.sourceRequestContext = .init(configurationID: "fixture", hosts: ["video.example=192.0.2.1"], networkPolicy: .system)
            let plan = MediaPlaybackNetworkPlan.make(media: original, enabled: false, settings: [:])
            XCTAssertNil(plan.bridgePolicy)
            let result = try await MediaBridgeNetworkPreparation.prepare(original, plan: plan) { _ in
                XCTFail("Local provider control must retain its existing transport"); throw CancellationError()
            }
            XCTAssertEqual(result.url, original.url)
        }
    }
    func testMissingSourceCapabilityCannotSilentlyLoadDirectMedia() async throws {
        var original = media("https://video.example/a.mp4")
        original.sourceRequestContext = .init(configurationID: "fixture", hosts: ["video.example=192.0.2.1"], networkPolicy: .system)
        let plan = MediaPlaybackNetworkPlan.make(media: original, enabled: false, settings: [:])
        do {
            _ = try await MediaBridgeNetworkPreparation.prepare(original, plan: plan) { _ in XCTFail("Not ready"); throw CancellationError() }
            XCTFail("Source routing was bypassed")
        } catch { XCTAssertTrue(error is AppError) }
    }
    func testSourceScopeDisablesOnlyTheInMemoryMasterOptimization() async throws {
        var original = media("https://video.example/master.m3u8")
        original.sourceRequestContext = .init(configurationID: "fixture", hosts: ["video.example=192.0.2.1"], networkPolicy: .system)
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000,RESOLUTION=1280x720\nlow.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=2000,RESOLUTION=1920x1080\nhigh.m3u8\n"
        original.hlsStartupSelection = try XCTUnwrap(HLSStartupSelection.select(from: Data(master.utf8), baseURL: original.url))
        let prepared = try await MediaBridgeNetworkPreparation.prepare(original,
            plan: .make(media: original, enabled: false, settings: [:]),
            sourceEndpoint: URL(string: "http://127.0.0.1:19978/v1/source-network/" + UUID().uuidString)!) { request in
                (Data(#"{"ok":true,"path":"/proxy/media/12345678-1234-1234-1234-123456789abc"}"#.utf8),
                 HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        XCTAssertNil(prepared.hlsStartupSelection); XCTAssertNotNil(original.hlsStartupSelection)
    }

}
