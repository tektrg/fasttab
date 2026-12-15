import Testing
@testable import FastTabSync

/// Where the reader opens an article: mid-read resumes, unstarted and finished start at the top.
@Suite("Reader open position")
struct ReaderOpenPositionTests {
    @Test("A fresh article (no saved progress) opens at the top")
    func freshOpensAtTop() {
        #expect(ReaderOpenPosition.start(savedProgress: 0) == 0)
        #expect(ReaderOpenPosition.start(savedProgress: 0.004) == 0)
    }

    @Test("A part-read article resumes where it was left")
    func midReadResumes() {
        #expect(ReaderOpenPosition.start(savedProgress: 0.4) == 0.4)
        #expect(ReaderOpenPosition.start(savedProgress: 0.98) == 0.98)
    }

    @Test("A finished article opens at the top, never parked at the end")
    func finishedOpensAtTop() {
        #expect(ReaderOpenPosition.start(savedProgress: LinkShelves.finishedThreshold) == 0)
        #expect(ReaderOpenPosition.start(savedProgress: 1) == 0)
    }

    @Test("Bad stored values open at the top")
    func badValuesOpenAtTop() {
        #expect(ReaderOpenPosition.start(savedProgress: -1) == 0)
        #expect(ReaderOpenPosition.start(savedProgress: 7) == 0)
        #expect(ReaderOpenPosition.start(savedProgress: .nan) == 0)
    }

    @Test("Opening a finished article at the top lets a reread count")
    func finishedReopenCountsReread() {
        var session = ReadSession(startProgress: ReaderOpenPosition.start(savedProgress: 1))
        #expect(session.record(progress: 0.5) == false)
        #expect(session.record(progress: 1) == true)
    }
}
