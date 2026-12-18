import Foundation
import XCTest
import OKVideoCore
@testable import OKVideoMac

@MainActor
final class ConfigurationDepotSelectionTests: XCTestCase {
    private func depot() async throws -> ConfigurationDepot {
        let capture = DepotDescriptorCapture()
        do {
            _ = try await ConfigurationLoader(httpClient: DepotNoRequestHTTP()).load(.pasted(
                text: #"{"urls":[{"name":"First","url":"https://fixture.invalid/one"},{"name":"Invalid","url":"file:///private/secret"},{"name":"Second","url":"https://fixture.invalid/two"}]}"#,
                baseURL: nil), selectingDepot: { value in
                    await capture.set(value)
                    throw CancellationError()
                })
        } catch is CancellationError {}
        let value = await capture.value
        return try XCTUnwrap(value)
    }
    private func pending(_ controller: ConfigurationDepotSelectionController) async throws -> ConfigurationDepotSelectionController.Pending {
        for _ in 0..<1000 { if let pending = controller.pending { return pending }; await Task.yield() }
        return try XCTUnwrap(controller.pending)
    }
    func testChoiceResumesExactlyOnceAndClearsPresentation() async throws {
        let controller = ConfigurationDepotSelectionController(), depot = try await depot()
        let task = Task { try await controller.choose(depot) }
        let pending = try await pending(controller)
        controller.select(2, requestID: pending.id)
        controller.select(0, requestID: pending.id)
        let result = try await task.value
        XCTAssertEqual(result, 2)
        XCTAssertNil(controller.pending)
    }
    func testInvalidAndUnlistedEntriesDoNotCompleteSelection() async throws {
        let controller = ConfigurationDepotSelectionController(), depot = try await depot()
        let task = Task { try await controller.choose(depot) }
        let pending = try await pending(controller)
        for index in [-1, 1, 128] { controller.select(index, requestID: pending.id); XCTAssertEqual(controller.pending?.id, pending.id) }
        controller.cancel()
        do { _ = try await task.value; XCTFail() } catch is CancellationError {}
    }
    func testCancellationClearsPendingAndLateTapCannotResumeIt() async throws {
        let controller = ConfigurationDepotSelectionController(), depot = try await depot()
        let task = Task { try await controller.choose(depot) }
        let pending = try await pending(controller)
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch is CancellationError {}
        controller.select(0, requestID: pending.id)
        XCTAssertNil(controller.pending)
    }
    func testAlreadyCancelledTaskDoesNotPresentAChooser() async throws {
        let controller = ConfigurationDepotSelectionController(), depot = try await depot()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await controller.choose(depot)
        }
        do { _ = try await task.value; XCTFail() } catch is CancellationError {}
        XCTAssertNil(controller.pending)
    }
    func testOldButtonAndCancellationCannotAffectNextNestedSelection() async throws {
        let controller = ConfigurationDepotSelectionController(), depot = try await depot()
        let first = Task { try await controller.choose(depot) }
        let old = try await pending(controller)
        controller.select(0, requestID: old.id)
        _ = try await first.value
        let second = Task { try await controller.choose(depot) }
        let current = try await pending(controller)
        XCTAssertNotEqual(old.id, current.id)
        controller.select(0, requestID: old.id)
        controller.cancel(id: old.id)
        XCTAssertEqual(controller.pending?.id, current.id)
        controller.select(2, requestID: current.id)
        let result = try await second.value
        XCTAssertEqual(result, 2)
    }
    func testOverlappingRequestDoesNotReplacePendingContinuation() async throws {
        let controller = ConfigurationDepotSelectionController(), depot = try await depot()
        let first = Task { try await controller.choose(depot) }
        let old = try await pending(controller)
        do { _ = try await controller.choose(depot); XCTFail() } catch {}
        XCTAssertEqual(controller.pending?.id, old.id)
        controller.cancel()
        do { _ = try await first.value; XCTFail() } catch is CancellationError {}
    }
    func testLoaderCancellationThroughPresentedChooserNeverFetchesChild() async throws {
        let controller = ConfigurationDepotSelectionController()
        let task = Task {
            try await ConfigurationLoader(httpClient: DepotNoRequestHTTP()).load(.pasted(
                text: #"{"urls":[{"url":"https://fixture.invalid/child"}]}"#, baseURL: nil),
                selectingDepot: { try await controller.choose($0) })
        }
        _ = try await pending(controller)
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch is CancellationError {}
        XCTAssertNil(controller.pending)
    }
}
private actor DepotDescriptorCapture {
    var value: ConfigurationDepot?
    func set(_ value: ConfigurationDepot) { self.value = value }
}
private struct DepotNoRequestHTTP: HTTPClient {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        XCTFail("No child may be downloaded during listing or cancellation")
        throw URLError(.cancelled)
    }
}
