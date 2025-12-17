import XCTest
import AVFoundation
@testable import ContextScribe

final class CircularAudioBufferTests: XCTestCase {
    var buffer: CircularAudioBuffer!

    override func setUp() {
        super.setUp()
        buffer = CircularAudioBuffer(duration: 1.5, sampleRate: 16000)
    }

    override func tearDown() {
        buffer = nil
        super.tearDown()
    }

    // MARK: - Initialization Tests

    func testInitialization() {
        XCTAssertNotNil(buffer)
        XCTAssert(buffer.isEmpty)
        XCTAssertEqual(buffer.bufferCount, 0)
        XCTAssertEqual(buffer.totalFrames, 0)
    }

    // MARK: - Write and Flush Tests

    func testWriteBuffer() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer1 = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!

        self.buffer.write(buffer1)

        XCTAssertEqual(self.buffer.bufferCount, 1)
        XCTAssertFalse(self.buffer.isEmpty)
    }

    func testFlushBuffers() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer1 = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        let buffer2 = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!

        self.buffer.write(buffer1)
        self.buffer.write(buffer2)

        let flushed = self.buffer.flush()

        XCTAssertEqual(flushed.count, 2)
        XCTAssert(self.buffer.isEmpty)
        XCTAssertEqual(self.buffer.bufferCount, 0)
    }

    func testClear() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer1 = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!

        self.buffer.write(buffer1)
        XCTAssertEqual(self.buffer.bufferCount, 1)

        self.buffer.clear()

        XCTAssert(self.buffer.isEmpty)
        XCTAssertEqual(self.buffer.bufferCount, 0)
        XCTAssertEqual(self.buffer.totalFrames, 0)
    }

    // MARK: - Circular Buffer Overflow Tests

    func testBufferCapacityLimit() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!

        // Write more buffers than capacity allows
        for _ in 0..<20 {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
            buffer.frameLength = 4096
            self.buffer.write(buffer)
        }

        // Should maintain only the recent buffers up to capacity
        // Capacity is roughly: (16000 * 1.5) / 4096 ≈ 5-6 buffers
        XCTAssert(self.buffer.bufferCount <= 7) // Allow small margin
    }

    // MARK: - Format Tests

    func testFormatStorage() throws {
        XCTAssertNil(buffer.getFormat())

        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let audioBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!

        buffer.write(audioBuffer)

        let storedFormat = buffer.getFormat()
        XCTAssertNotNil(storedFormat)
        XCTAssertEqual(storedFormat?.sampleRate, 16000)
        XCTAssertEqual(storedFormat?.channelCount, 1)
    }

    func testFormatConsistency() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer1 = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        let buffer2 = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!

        self.buffer.write(buffer1)
        let format1 = self.buffer.getFormat()

        self.buffer.write(buffer2)
        let format2 = self.buffer.getFormat()

        XCTAssertEqual(format1?.sampleRate, format2?.sampleRate)
        XCTAssertEqual(format1?.channelCount, format2?.channelCount)
    }

    // MARK: - Audio Level Tests

    func testGetCurrentLevel() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let audioBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        audioBuffer.frameLength = 4096

        // Fill with some audio samples (sine wave)
        if let channelData = audioBuffer.floatChannelData {
            for i in 0..<Int(audioBuffer.frameLength) {
                let phase = Float(i) / Float(audioBuffer.frameLength)
                channelData[0][i] = sin(phase * 2 * .pi) * 0.5 // 50% amplitude
            }
        }

        buffer.write(audioBuffer)
        let level = buffer.getCurrentLevel()

        XCTAssertNotNil(level)
        // Level should be negative dB (between -20 and -10 for 50% amplitude)
        XCTAssert(level! < 0)
        XCTAssert(level! > -20)
    }

    func testCurrentLevelEmpty() {
        let level = buffer.getCurrentLevel()
        XCTAssertNil(level)
    }

    // MARK: - Thread Safety Tests

    func testConcurrentWrites() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        // let expectation = XCTestExpectation(description: "Concurrent writes") // Unused

        DispatchQueue.concurrentPerform(iterations: 10) { i in
            let audioBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
            self.buffer.write(audioBuffer)
        }

        // Should not crash
        XCTAssert(self.buffer.bufferCount > 0)
    }

    func testConcurrentReadWrite() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let expectation = XCTestExpectation(description: "Concurrent read/write")
        expectation.expectedFulfillmentCount = 2

        DispatchQueue.global().async {
            for _ in 0..<5 {
                let audioBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
                self.buffer.write(audioBuffer)
            }
            expectation.fulfill()
        }

        DispatchQueue.global().async {
            for _ in 0..<3 {
                _ = self.buffer.getCurrentLevel()
            }
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 5)
    }

    // MARK: - State Tests

    func testEmptyStateAfterFlush() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let audioBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!

        buffer.write(audioBuffer)
        XCTAssertFalse(buffer.isEmpty)

        _ = buffer.flush()
        XCTAssert(buffer.isEmpty)
        XCTAssertEqual(buffer.totalFrames, 0)
    }

    func testTotalFramesTracking() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let audioBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        audioBuffer.frameLength = 4096

        buffer.write(audioBuffer)
        XCTAssertEqual(buffer.totalFrames, 4096)

        let audioBuffer2 = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048)!
        audioBuffer2.frameLength = 2048
        buffer.write(audioBuffer2)

        XCTAssertEqual(buffer.totalFrames, 6144)
    }

    // MARK: - Edge Cases

    func testZeroFrameBuffer() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let audioBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        // frameLength defaults to 0

        buffer.write(audioBuffer)
        XCTAssertEqual(buffer.totalFrames, 0)
    }

    func testMultipleDifferentSampleRates() throws {
        let format1 = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let format2 = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!

        let buffer1 = AVAudioPCMBuffer(pcmFormat: format1, frameCapacity: 4096)!
        let buffer2 = AVAudioPCMBuffer(pcmFormat: format2, frameCapacity: 4096)!

        self.buffer.write(buffer1)
        // Should not crash when writing different format
        // (In real app, should handle gracefully)
        self.buffer.write(buffer2)

        XCTAssertEqual(self.buffer.bufferCount, 2)
    }

    func testRepeatedFlushes() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let audioBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!

        buffer.write(audioBuffer)
        _ = buffer.flush()
        _ = buffer.flush() // Second flush on empty buffer

        XCTAssert(buffer.isEmpty)
    }
}
