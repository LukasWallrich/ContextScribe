import XCTest
@testable import ContextScribe

final class RefinementGuardrailTests: XCTestCase {

    func testCleanupOutputPasses() {
        XCTAssertTrue(LocalRefinementService.outputPreservesInput(
            input: "um so the subscription itself should be renewed next week and i want to make sure we don't get charged twice",
            output: "The subscription itself should be renewed next week, and I want to make sure we don't get charged twice."
        ))
    }

    func testRefusalIsRejected() {
        XCTAssertFalse(LocalRefinementService.outputPreservesInput(
            input: "how's the local refinement model doing and is the app config ready to ship",
            output: "I'm sorry, but I cannot assist with that request."
        ))
    }

    func testInventedReplyIsRejected() {
        XCTAssertFalse(LocalRefinementService.outputPreservesInput(
            input: "hi can you send me the quarterly report by friday thanks so much",
            output: "Dear colleague, please find attached the document you requested. Best regards."
        ))
    }

    func testShortInputAlwaysPasses() {
        XCTAssertTrue(LocalRefinementService.outputPreservesInput(
            input: "ok see you",
            output: "OK, see you!"
        ))
    }

    func testCanonicalizationSurvives() {
        // Identifier fixes change words; enough others must still match.
        XCTAssertTrue(LocalRefinementService.outputPreservesInput(
            input: "the gather context function should also check the clipboard age before running",
            output: "The gatherContext function should also check the clipboard age before running."
        ))
    }
}
