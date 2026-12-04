import XCTest
import IndieTestSupport
import FastTabSync
@testable import FastTabMobile

/// The word goal moved into the app group (so Focus extensions read it): migration + bounds.
final class ReadingGoalTests: XCTestCase {
    func testAppGroupIdMatchesSync() {
        XCTAssertEqual(ReadingGoal.appGroupIdentifier, SyncConstants.appGroupIdentifier)
    }

    func testMigrationCopiesOldGoalOnce() {
        withTestDefaults("ReadingGoalOld") { old in
            withTestDefaults("ReadingGoalGroup") { group in
                old.set(6_000, forKey: ReadingGoal.defaultsKey)
                ReadingGoal.migrate(from: old, to: group)
                XCTAssertEqual(ReadingGoal.dailyWords(in: group), 6_000)
                group.set(4_000, forKey: ReadingGoal.defaultsKey)
                ReadingGoal.migrate(from: old, to: group)
                XCTAssertEqual(ReadingGoal.dailyWords(in: group), 4_000, "never overwrites a newer group value")
            }
        }
    }

    func testMissingOrOutOfRangeFallsBackToDefault() {
        withTestDefaults("ReadingGoalBounds") { group in
            ReadingGoal.migrate(from: group, to: group)
            XCTAssertEqual(ReadingGoal.dailyWords(in: group), ReadingGoal.defaultDailyWords)
            group.set(10, forKey: ReadingGoal.defaultsKey)
            XCTAssertEqual(ReadingGoal.dailyWords(in: group), ReadingGoal.defaultDailyWords)
        }
    }

    /// Default is 15 min of reading (250 wpm), and the More stepper can land on it.
    func testDefaultIsFifteenMinutesAndReachableByStepper() {
        XCTAssertEqual(ReadingGoal.defaultDailyWords, 3_750)
        XCTAssertEqual(FocusGate.goalMinutes(words: ReadingGoal.defaultDailyWords), 15)
        XCTAssertEqual((ReadingGoal.defaultDailyWords - ReadingGoal.range.lowerBound) % ReadingGoal.step, 0)
    }

    func testSavedGoalIsKept() {
        withTestDefaults("ReadingGoalSaved") { group in
            group.set(3_000, forKey: ReadingGoal.defaultsKey)
            XCTAssertEqual(ReadingGoal.dailyWords(in: group), 3_000)
        }
    }
}
