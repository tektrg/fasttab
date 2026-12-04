import XCTest
@testable import FastTabMobile

/// Focus reading rules: when picked apps are shielded, the goal latch, escape hatch and day edges.
final class FocusGateTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        return c
    }()
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, cal: Calendar? = nil) -> Date {
        (cal ?? self.cal).date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    private func input(words: Double = 0, goal: Int = 3_750, now: Date? = nil, record: FocusDayRecord? = nil,
                       auth: FocusAuth = .approved, mode: FocusMode = .dailyGoal) -> FocusInputs {
        FocusInputs(powerUpEnabled: true, switchedOn: true, auth: auth, hasSelection: true, mode: mode,
                    wordsToday: words, goalWords: goal, now: now ?? date(4, 9), calendar: cal, record: record)
    }

    func testShieldsUntilGoalMet() {
        XCTAssertTrue(FocusGate.evaluate(input(words: 2_000)).shouldShield)
        let met = FocusGate.evaluate(input(words: 3_750))
        XCTAssertEqual(met.state, .goalMet)
        XCTAssertTrue(met.record.goalMet)
    }

    func testOffWhenPowerUpOffSwitchOffOrNoApps() {
        var i = input(); i.powerUpEnabled = false
        XCTAssertEqual(FocusGate.evaluate(i).state, .off)
        i = input(); i.switchedOn = false
        XCTAssertEqual(FocusGate.evaluate(i).state, .off)
        i = input(); i.hasSelection = false
        XCTAssertEqual(FocusGate.evaluate(i).state, .off)
    }

    func testRevokedOrMissingAuthNeedsPermissionAndNeverShields() {
        for auth in [FocusAuth.denied, .notDetermined] {
            let d = FocusGate.evaluate(input(auth: auth))
            XCTAssertEqual(d.state, .needsPermission)
            XCTAssertFalse(d.shouldShield)
        }
    }

    func testGoalRaisedAfterMetNeverReshieldsSameDay() {
        let met = FocusGate.evaluate(input(words: 3_800)).record
        let later = FocusGate.evaluate(input(words: 3_800, goal: 10_000, now: date(4, 20), record: met))
        XCTAssertEqual(later.state, .goalMet)
    }

    func testGoalLoweredMidDayUnshields() {
        XCTAssertEqual(FocusGate.evaluate(input(words: 2_000, goal: 1_500)).state, .goalMet)
    }

    func testMidnightResetsLatchAndEscapes() {
        var rec = FocusGate.evaluate(input(words: 4_000, now: date(4, 23, 59))).record
        rec.escapeUses = 2
        let next = FocusGate.evaluate(input(words: 0, now: date(5, 0, 0), record: rec))
        XCTAssertTrue(next.shouldShield)
        XCTAssertFalse(next.record.goalMet)
        XCTAssertEqual(next.record.escapeUses, 0)
        XCTAssertEqual(next.record.day.key, "2026-12-05")
    }

    func testTimeZoneChangeUsesDeviceDay() {
        // Goal met on Dec 4 in Vietnam; flying west to London where it is still Dec 4: still met.
        let met = FocusGate.evaluate(input(words: 4_000, now: date(4, 8))).record
        var london = Calendar(identifier: .gregorian); london.timeZone = TimeZone(identifier: "Europe/London")!
        var i = input(words: 0, now: date(4, 8), record: met); i.calendar = london   // 01:00 Dec 4 London
        XCTAssertEqual(FocusGate.evaluate(i).state, .goalMet)
        // Flying east to Tokyo where it is already Dec 5: a new day, shield again.
        var tokyo = Calendar(identifier: .gregorian); tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        i = input(words: 0, now: date(4, 23), record: met); i.calendar = tokyo
        XCTAssertTrue(FocusGate.evaluate(i).shouldShield)
    }

    func testEscapeHatchTwicePerDayThenRefused() {
        let now = date(4, 10)
        var d = FocusGate.evaluate(input(now: now))
        let r1 = FocusGate.useEscape(d, now: now)!
        XCTAssertEqual(FocusGate.evaluate(input(now: now, record: r1)).state, .escapeHatch(until: now.addingTimeInterval(900)))
        // Still escaping: a second escape is refused (not shielding).
        XCTAssertNil(FocusGate.useEscape(FocusGate.evaluate(input(now: now, record: r1)), now: now))
        // After 15 min it re-shields.
        let later = date(4, 10, 15)
        d = FocusGate.evaluate(input(now: later, record: r1))
        XCTAssertTrue(d.shouldShield)
        XCTAssertNil(d.record.escapeUntil)
        let r2 = FocusGate.useEscape(d, now: later)!
        XCTAssertEqual(FocusGate.escapesLeft(r2, now: later, calendar: cal), 0)
        let after = FocusGate.evaluate(input(now: date(4, 11), record: r2))
        XCTAssertNil(FocusGate.useEscape(after, now: date(4, 11)))
    }

    /// Screen Time may wake the monitor a little before the interval end: an escape (or session)
    /// ending within the wake tolerance counts as over, so that wake-up re-shields.
    func testEscapeEndingWithinWakeToleranceIsOver() {
        let start = date(4, 10)
        let r = FocusGate.useEscape(FocusGate.evaluate(input(now: start)), now: start)!
        let earlyWake = r.escapeUntil!.addingTimeInterval(-30)
        let d = FocusGate.evaluate(input(now: earlyWake, record: r))
        XCTAssertTrue(d.shouldShield)
        XCTAssertNil(d.record.escapeUntil)
        let tooEarly = r.escapeUntil!.addingTimeInterval(-(FocusGate.wakeTolerance + 1))
        XCTAssertEqual(FocusGate.evaluate(input(now: tooEarly, record: r)).state, .escapeHatch(until: r.escapeUntil!))
    }

    func testTimedSessionEndingWithinWakeToleranceIsOver() {
        var i = input(mode: .timedSession)
        i.sessionEndsAt = date(4, 9, 25)
        i.now = date(4, 9, 25).addingTimeInterval(-30)
        XCTAssertEqual(FocusGate.evaluate(i).state, .off)
    }

    func testTimedSessionShieldsOnlyUntilEnd() {
        var i = input(words: 9_999, mode: .timedSession)
        XCTAssertEqual(FocusGate.evaluate(i).state, .off)
        i.sessionEndsAt = date(4, 9, 25)
        XCTAssertTrue(FocusGate.evaluate(i).shouldShield, "a session shields even when the goal is met")
        i.now = date(4, 9, 25)
        XCTAssertEqual(FocusGate.evaluate(i).state, .off)
    }

    func testWhileReadingShieldsOnlyWithReaderOpenAndFreshHeartbeat() {
        var i = input(mode: .whileReading)
        XCTAssertEqual(FocusGate.evaluate(i).state, .off)
        i.readerOpen = true
        XCTAssertEqual(FocusGate.evaluate(i).state, .off, "no heartbeat yet")
        i.readerHeartbeat = i.now.addingTimeInterval(-FocusGate.readerHeartbeatEvery)
        XCTAssertTrue(FocusGate.evaluate(i).shouldShield)
        // App killed with the reader open: the 15-min safety wake-up finds a stale beat and unshields.
        i.readerHeartbeat = i.now.addingTimeInterval(-15 * 60)
        XCTAssertEqual(FocusGate.evaluate(i).state, .off)
    }

    func testTemptationsCountPerDay() {
        var r = FocusGate.resistTemptation(nil, now: date(4, 9), calendar: cal)
        r = FocusGate.resistTemptation(r, now: date(4, 10), calendar: cal)
        XCTAssertEqual(r.temptationsResisted, 2)
        XCTAssertEqual(FocusGate.resistTemptation(r, now: date(5, 1), calendar: cal).temptationsResisted, 1)
    }

    func testLabels() {
        XCTAssertEqual(FocusGate.progressLabel(wordsToday: 2_000, goalWords: 3_750), "8 of 15 min read")
        XCTAssertEqual(FocusGate.progressLabel(wordsToday: 99_999, goalWords: 3_750), "15 of 15 min read")
        XCTAssertEqual(FocusGate.goalMinutes(words: 3_000), 12)
        XCTAssertEqual(FocusGate.goalMinutes(words: 0), 1)
    }
}
