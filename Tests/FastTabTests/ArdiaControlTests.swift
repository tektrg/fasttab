import Foundation
import Testing
@testable import FastTab

/// Two windows mirroring the same profiles, as `ardia tabs --json` prints them (Ardia 0.2.51).
/// The focused window is second in the file and shows Work; the other shows Home.
private let sample = """
{"profiles":[{"id":"default","name":"Work"},{"id":"p-2","name":"Home"}],
 "windows":[
  {"id":"w-b","kind":"normal","focused":false,"profile":"p-2","profileName":"Home","activeTab":"b-home1","spaces":[
    {"profile":"default","profileName":"Work","shown":false,"activeTab":"b-work2","topApps":[{"type":"tab","id":"b-mail","url":"https://mail.test/other-page","title":"Mail","pinned":true}],"pinned":[],"tabs":[
      {"type":"tab","id":"b-work2","url":"https://two.test/","title":"Two"},
      {"type":"tab","id":"b-only","url":"https://only-b.test/","title":"Only B"}]},
    {"profile":"p-2","profileName":"Home","shown":true,"activeTab":"b-home1","topApps":[],"pinned":[],"tabs":[
      {"type":"tab","id":"b-home1","url":"https://home.test/","title":"Home page"}]}]},
  {"id":"w-a","kind":"normal","focused":true,"profile":"default","profileName":"Work","activeTab":"a-work2","spaces":[
    {"profile":"default","profileName":"Work","shown":true,"activeTab":"a-work2","topApps":[{"type":"tab","id":"a-mail","url":"https://mail.test/","title":"Mail","pinned":true}],"pinned":[],"tabs":[
      {"type":"group","id":"g-1","name":"G","items":[
        {"type":"group","id":"g-2","name":"Nested","items":[{"type":"tab","id":"a-work2","url":"https://two.test/","title":"Two"}]}]},
      {"type":"tab","id":"a-dup1","url":"https://dup.test/","title":"Dup"},
      {"type":"tab","id":"a-dup2","url":"https://dup.test/","title":"Dup"}]},
    {"profile":"p-2","profileName":"Home","shown":false,"activeTab":"a-home1","topApps":[],"pinned":[],"tabs":[
      {"type":"tab","id":"a-home1","url":"https://home.test/","title":"Home page"}]}]}]}
"""

private func row(_ url: String, profile: String? = nil, window: Int? = nil, tab: Int? = nil) -> BrowserSearchResult {
    BrowserSearchResult(title: "t", url: url, browserName: "Ardia", type: .tab, timestamp: Date(),
                        windowIndex: window, tabIndex: tab, profileName: profile)
}

private final class Calls: @unchecked Sendable { var list: [[String]] = [] }

private func control(_ calls: Calls, tabs: String? = sample, actions: String? = "") -> ArdiaControl {
    ArdiaControl { arguments in
        calls.list.append(arguments)
        return arguments == ["tabs", "--json"] ? tabs : actions
    }
}

struct ArdiaControlTests {
    private let layout = ArdiaTabLayout(json: Data(sample.utf8))!

    @Test func listsEachMirroredTabOnceIncludingNestedGroups() {
        #expect(layout.copies.count == 9)
        #expect(layout.tabs.map(\.id) == ["a-mail", "a-work2", "a-dup1", "a-dup2", "b-only", "b-home1"])
        #expect(layout.tabs.map(\.window) == [1, 1, 1, 1, 2, 2])
        #expect(layout.tabs.last?.profileName == "Home")
    }

    @Test func focusedWindowIsFirstAndEachWindowHasOneActiveTab() {
        #expect(layout.tabs.filter(\.isActive).map(\.id) == ["a-work2", "b-home1"])
        #expect(layout.tabs.first?.windowTitle == "Two")
        #expect(layout.tabs.last?.windowTitle == "Home page")
    }

    @Test func unreadableOutputIsNotAnEmptyList() {
        #expect(ArdiaTabLayout(json: Data("{}".utf8)) == nil)
        #expect(ArdiaTabLayout(json: Data("oops".utf8)) == nil)
        #expect(ArdiaTabLayout(json: Data(#"{"windows":[]}"#.utf8))?.tabs.isEmpty == true)
    }

    @Test func activatePrefersAWindowAlreadyOnTheProfile() {
        let home = layout.tabs.last!
        #expect(layout.tabToActivate(for: row(home.url, profile: "Home", window: home.window, tab: home.index))?.id == "b-home1")
        #expect(layout.tabToActivate(for: row(home.url))?.id == "b-home1")
        #expect(layout.tabToActivate(for: row("https://two.test/", profile: "Work"))?.id == "a-work2")
        // Only in a window on another profile: that copy is all there is.
        #expect(layout.tabToActivate(for: row("https://only-b.test/"))?.id == "b-only")
        #expect(layout.tabToActivate(for: row("https://gone.test/")) == nil)
        let dup = layout.tabs[3]
        #expect(layout.tabToActivate(for: row(dup.url, window: 1, tab: dup.index))?.id == "a-dup2")
    }

    @Test func activateUsesTheFrontWindowWhenNoWindowShowsTheProfile() {
        let hidden = sample.replacingOccurrences(of: #""profileName":"Home","shown":true"#, with: #""profileName":"Home","shown":false"#)
        let layout = ArdiaTabLayout(json: Data(hidden.utf8))!
        #expect(layout.tabToActivate(for: row("https://home.test/", profile: "Home"))?.id == "a-home1")
        let calls = Calls()
        #expect(!control(calls, tabs: hidden).open(row("https://new.test/", profile: "Home"), folderProfileName: "Home"))
        #expect(calls.list == [["tabs", "--json"]])
        // Home has no folder of its own: launching can't name it, so the front window switches.
        #expect(control(calls, tabs: hidden).open(row("https://new.test/", profile: "Home"), folderProfileName: nil))
        #expect(calls.list.contains(["tabs", "open", "--window", "w-a", "--profile", "p-2", "--activate", "https://new.test/"]))
    }

    @Test func activateRaisesTheOtherWindowBeforeShowingTheTab() {
        let calls = Calls()
        #expect(control(calls).activate(row("https://home.test/", profile: "Home")))
        #expect(calls.list.dropFirst() == [["call", "windows.focus", "-p", "window=w-b"], ["tabs", "activate", "b-home1"]])
        let front = Calls()
        #expect(control(front).activate(row("https://two.test/", profile: "Work")))
        #expect(front.list.dropFirst() == [["tabs", "activate", "a-work2"]])
    }

    @Test func aWindowThatCannotBeRaisedFallsBackToTheFrontCopy() {
        let calls = Calls()
        let ardia = ArdiaControl { arguments in
            calls.list.append(arguments)
            if arguments == ["tabs", "--json"] { return sample }
            return arguments.contains("windows.focus") ? nil : ""
        }
        #expect(ardia.activate(row("https://home.test/", profile: "Home")))
        #expect(calls.list.last == ["tabs", "activate", "a-home1"])
    }

    private let openInHomeWindow = [
        ["tabs", "open", "--window", "w-b", "--profile", "p-2", "--activate", "https://new.test/"],
        ["call", "windows.focus", "-p", "window=w-b"],
    ]

    @Test func openGoesToTheWindowShowingTheProfile() {
        for folder in ["Home", nil] {
            let calls = Calls()
            #expect(control(calls).open(row("https://new.test/", profile: "home"), folderProfileName: folder))
            #expect(Array(calls.list.dropFirst()) == openInHomeWindow)
        }
        // A row that stored the folder ("Profile 2") instead of the name.
        let calls = Calls()
        #expect(control(calls).open(row("https://new.test/", profile: "Profile 2"), folderProfileName: "Home"))
        #expect(Array(calls.list.dropFirst()) == openInHomeWindow)

        #expect(!control(Calls()).open(row("https://new.test/", profile: "Nobody"), folderProfileName: nil))
        #expect(!control(Calls()).open(row("https://new.test/"), folderProfileName: nil))
        #expect(!control(Calls()).open(row("--pin", profile: "Home"), folderProfileName: "Home"))
        #expect(!control(Calls(), actions: nil).open(row("https://new.test/", profile: "Home"), folderProfileName: "Home"))
    }

    /// Windows show Home and Other; Work is hidden and shares its data with Home.
    @Test func historyOpensInAWindowOfAProfileSharingItsData() {
        let tabs = sample
            .replacingOccurrences(of: #""profileName":"Work","shown":true"#, with: #""profileName":"Work","shown":false"#)
        let calls = Calls()
        let ardia = ArdiaControl { arguments in
            calls.list.append(arguments)
            if arguments == ["tabs", "--json"] { return tabs }
            return arguments.contains("profiles.list")
                ? #"[{"id":"default","sharesDataWith":["p-2"]},{"id":"p-2","sharesDataWith":["default"]}]"# : ""
        }
        let visit = BrowserSearchResult(title: "t", url: "https://new.test/", browserName: "Ardia", type: .history,
                                        timestamp: Date(), profileName: "Work")
        #expect(ardia.open(visit, folderProfileName: "Work"))
        #expect(Array(calls.list.suffix(2)) == openInHomeWindow)
        // A pinned tab of Work belongs to Work alone.
        #expect(!ardia.open(row("https://new.test/", profile: "Work"), folderProfileName: "Work"))
    }

    @Test func anOpenThatAnsweredTooLateIsNotOpenedTwice() {
        let calls = Calls()
        let after = sample.replacingOccurrences(
            of: #"{"type":"tab","id":"b-home1""#,
            with: #"{"type":"tab","id":"b-new","url":"https://new.test/","title":"N"},{"type":"tab","id":"b-home1""#)
        let ardia = ArdiaControl { arguments in
            calls.list.append(arguments)
            if arguments == ["tabs", "--json"] { return calls.list.count == 1 ? sample : after }
            return arguments.contains("open") ? nil : ""
        }
        #expect(ardia.open(row("https://new.test/", profile: "Home"), folderProfileName: "Home"))
    }

    @Test func mirrorsAreNotAmbiguousButRealDuplicatesAre() {
        #expect(layout.tabToClose(for: row("https://two.test/"), allowPositionalFallback: false) == .tab("a-work2")
            || layout.tabToClose(for: row("https://two.test/"), allowPositionalFallback: false) == .tab("b-work2"))
        #expect(layout.tabToClose(for: row("https://dup.test/"), allowPositionalFallback: false) == .ambiguous)
        #expect(layout.tabToClose(for: row("https://dup.test/"), allowPositionalFallback: true) == .tab("a-dup1"))
        #expect(layout.tabToClose(for: row("https://gone.test/"), allowPositionalFallback: true) == .notFound)
        #expect(layout.tabToClose(for: row("https://home.test/", profile: "Work"), allowPositionalFallback: true) == .notFound)
    }

    @Test func closeReportsWhatArdiaDid() {
        let calls = Calls()
        #expect(control(calls).close(row("https://only-b.test/"), allowPositionalFallback: false) == .closed)
        #expect(calls.list.last == ["tabs", "close", "b-only"])
        guard case .refused = control(calls, actions: nil).close(row("https://only-b.test/"), allowPositionalFallback: false) else {
            Issue.record("a failed close must not read as closed"); return
        }
    }

    @Test func closingAPinnedTabIsNotReportedAsClosed() {
        let calls = Calls()
        #expect(control(calls).close(row("https://mail.test/"), allowPositionalFallback: false)
            == .refused("Pinned in Ardia: put to sleep, not closed"))
        #expect(calls.list.last == ["tabs", "close", "a-mail"])
    }

    @Test func appleScriptNotFindingATabIsNotProofItIsGone() {
        #expect(ArdiaControl.trusted(appleScriptClose: .notFound) == .refused("Ardia could not be reached"))
        #expect(ArdiaControl.trusted(appleScriptClose: .closed) == .closed)
    }

    @Test func controlSwitchedOffFallsBack() {
        let calls = Calls()
        let off = control(calls, tabs: nil)
        #expect(off.layout() == nil)
        #expect(off.close(row("https://two.test/"), allowPositionalFallback: true) == nil)
        #expect(!off.activate(row("https://two.test/")))
        #expect(calls.list.allSatisfy { $0 == ["tabs", "--json"] })
    }
}
