import Foundation
@testable import PhotoSweepCore
import XCTest

final class StreamDeckProtocolTests: XCTestCase {
    func testDiscoveryRoundTrip() throws {
        let disc = StreamDeckDiscovery(port: 54321, token: "abcdef0123456789", pid: 4242)
        let line = try XCTUnwrap(StreamDeckCodec.encodeLine(disc))
        XCTAssertEqual(line.last, 0x0A)
        let decoded = try JSONDecoder().decode(StreamDeckDiscovery.self, from: line)
        XCTAssertEqual(decoded, disc)
    }

    func testStateAndInboundOutboundRoundTrip() throws {
        let state = StreamDeckState(
            category: "bursts",
            categoryIndex: 3,
            categoryLabel: "Bursts",
            categoryCount: 4,
            categoryBytesLabel: "380 MB",
            viewMode: "loupe",
            itemIndex: 1,
            itemCount: 4,
            itemId: "burst-1",
            filename: "IMG_1001.JPG",
            sizeLabel: "84 MB",
            savingsLabel: "66 MB",
            decision: "keepBestDeleteRest",
            decisionLabel: "Keep Best",
            canPrimaryClean: true,
            primaryCleanLabel: "Keep Best",
            primaryCleanAccent: "stage",
            isBurst: true,
            burstFrameIndex: 2,
            burstFrameCount: 10,
            burstKeeperCount: 2,
            burstDeleteCount: 8,
            isCurrentFrameKeeper: true,
            isVideo: false,
            isPlaying: false,
            zoom100: false,
            nasVerified: true,
            sortOption: "mostFrames",
            sortLabel: "Most Frames",
            thresholdLabel: "Burst 1/4",
            statusFilterLabel: "All",
            queuedCount: 3,
            queuedBytesLabel: "1.2 GB",
            canUndo: true,
            undoCount: 5,
            archiveDirConfigured: true,
            isApplying: false,
            isScanning: false,
            modalOpen: false
        )

        let msg = StreamDeckOutbound.state(state)
        let data = try XCTUnwrap(StreamDeckCodec.encodeLine(msg))
        let decoded = try JSONDecoder().decode(StreamDeckOutbound.self, from: data)
        XCTAssertEqual(decoded.type, "state")
        XCTAssertEqual(decoded.state, state)

        let inboundRaw = #"{"type":"command","id":"req-1","command":"navigate","payload":{"ticks":-2,"expectedItemId":"item-42"}}"#.data(using: .utf8)!
        let inbound = try XCTUnwrap(StreamDeckCodec.decodeInbound(inboundRaw))
        XCTAssertEqual(inbound.command, StreamDeckCommandName.navigate.rawValue)
        XCTAssertEqual(inbound.payload?.ticks, -2)
        XCTAssertEqual(inbound.payload?.expectedItemId, "item-42")
        XCTAssertEqual(StreamDeckCommandName.delete.isMutatingOrDestructive, true)
        XCTAssertEqual(StreamDeckCommandName.transcodeVideo.isMutatingOrDestructive, true)
        XCTAssertEqual(StreamDeckCommandName.navigate.isMutatingOrDestructive, false)
    }

    func testConstantTimeEquals() {
        XCTAssertTrue(StreamDeckCodec.constantTimeEquals("secret123", "secret123"))
        XCTAssertFalse(StreamDeckCodec.constantTimeEquals("secret123", "secret124"))
        XCTAssertFalse(StreamDeckCodec.constantTimeEquals("short", "longer"))
        XCTAssertFalse(StreamDeckCodec.constantTimeEquals("", ""))
    }
}
