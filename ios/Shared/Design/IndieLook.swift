import Foundation

/// The one switch for Fast Tab iOS's move onto the shared Indie design system
/// (plan: ~/01_Project/memory/Projects/fasttab-ios-design-system/plan.md).
///
/// ON in Debug builds (`INDIE_LOOK`, set in project.yml), OFF in Release, so TestFlight and
/// App Store builds keep the approved 1.0.0 look until its review ends. Only the DS layer
/// (FastTabMobile/DesignSystem) reads it; screens never branch on it.
/// Debug before/after screenshots: launch with `-IndieLookOff YES`.
/// Delete this file, the `legacy` values and the build setting once the new look ships.
enum IndieLook {
    #if INDIE_LOOK
    static let isOn = !UserDefaults.standard.bool(forKey: "IndieLookOff")
    #else
    static let isOn = false
    #endif

    /// `new` when the shared look is on, else the 1.0.0 value.
    @inline(__always)
    static func pick<T>(_ new: @autoclosure () -> T, legacy: @autoclosure () -> T) -> T {
        isOn ? new() : legacy()
    }
}
