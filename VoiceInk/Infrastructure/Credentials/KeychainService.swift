import Foundation

/// Stores credentials (API keys, license state) in the app's preferences instead of the Keychain.
/// Keychain items trust only the code signature that created them, so every build signed differently
/// asks for the login password; the preferences file is readable by the user's own processes only.
final class KeychainService {
    static let shared = KeychainService()

    enum Accessibility {
        case afterFirstUnlockThisDeviceOnly
    }

    enum ReadResult<Value> {
        case value(Value)
        case notFound
        case unavailable(OSStatus)
    }

    private let defaults = UserDefaults.standard
    private let prefix = "Credential_"

    private init() {}

    @discardableResult
    func save(_ value: String, forKey key: String, syncable: Bool = true, accessibility: Accessibility? = nil) -> Bool {
        save(data: Data(value.utf8), forKey: key)
    }

    @discardableResult
    func save(data: Data, forKey key: String, syncable: Bool = true, accessibility: Accessibility? = nil) -> Bool {
        defaults.set(data, forKey: prefix + key)
        return true
    }

    func getString(forKey key: String, syncable: Bool = true) -> String? {
        getData(forKey: key).map { String(decoding: $0, as: UTF8.self) }
    }

    func readString(forKey key: String, syncable: Bool = true) -> ReadResult<String> {
        getString(forKey: key).map { .value($0) } ?? .notFound
    }

    func getData(forKey key: String, syncable: Bool = true) -> Data? {
        defaults.data(forKey: prefix + key)
    }

    func readData(forKey key: String, syncable: Bool = true) -> ReadResult<Data> {
        getData(forKey: key).map { .value($0) } ?? .notFound
    }

    @discardableResult
    func delete(forKey key: String, syncable: Bool = true) -> Bool {
        defaults.removeObject(forKey: prefix + key)
        return true
    }

    func exists(forKey key: String, syncable: Bool = true) -> Bool? {
        getData(forKey: key) != nil
    }
}
