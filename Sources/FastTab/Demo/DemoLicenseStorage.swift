import Foundation

/// Demo mode's license store: in memory, never the keychain. Starts a fresh trial each launch,
/// so marketing media shows the working app (no "trial ended" lock, no keychain prompt on a
/// Mac or build that can't read Fast Tab's keychain items).
actor DemoLicenseStorage: LicenseStorage {
    private var trial: TrialRecord?
    private var license: StoredLicense?
    private var device: DeviceActivationIdentity?

    func loadTrial() -> TrialRecord? { trial }
    func saveTrial(_ trial: TrialRecord) { self.trial = trial }
    func loadLicense() -> StoredLicense? { license }
    func saveLicense(_ license: StoredLicense) { self.license = license }
    func deleteLicense() { license = nil }
    func loadDeviceIdentity() -> DeviceActivationIdentity? { device }
    func saveDeviceIdentity(_ identity: DeviceActivationIdentity) { device = identity }
}
