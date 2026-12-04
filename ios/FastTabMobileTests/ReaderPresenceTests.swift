import XCTest
@testable import FastTabMobile

/// While-reading Focus mode: a sheet over the reader keeps blocking; closing it or leaving the app ends it.
final class ReaderPresenceTests: XCTestCase {
    func testReadingFollowsReaderLifetimeAndScene() {
        var p = ReaderPresence()
        XCTAssertFalse(p.isReading)
        p.readerOpened()
        XCTAssertTrue(p.isReading)
        // A sheet/cover over the reader sends no lifetime event: still reading.
        XCTAssertTrue(p.isReading)
        p.scene(active: false)
        XCTAssertFalse(p.isReading, "app in background")
        p.scene(active: true)
        XCTAssertTrue(p.isReading)
        // Reader opened from a reader, then both closed.
        p.readerOpened(); p.readerClosed()
        XCTAssertTrue(p.isReading)
        p.readerClosed()
        XCTAssertFalse(p.isReading)
        p.readerClosed()
        p.readerOpened()
        XCTAssertTrue(p.isReading, "a stray extra close never goes negative")
    }
}
