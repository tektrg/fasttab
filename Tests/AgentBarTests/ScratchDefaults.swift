import Foundation
import IndieTestSupport

/// A scratch UserDefaults domain per call, so tests never touch the real one.
func makeScratchDefaults(_ purpose: String = "settings") -> UserDefaults {
    let defaults = TestDefaults.make("test.agentbar.\(purpose)")
    return defaults
}
