import CBluetoothMessaging
import Foundation
import Security

/// The private identity of this device: 32 random bytes from which all keys are derived.
public struct Identity: Sendable {
    /// Keep it secret: whoever has it can read our messages and write in our name.
    public let seed: Data

    /// A new identity. Without storing it, it is gone when the program ends; see `keychain(service:)`.
    public init() {
        var b = [UInt8](repeating: 0, count: 32)
        precondition(SecRandomCopyBytes(kSecRandomDefault, b.count, &b) == errSecSuccess)
        seed = Data(b)
    }
    /// One that you have stored yourself. Nil unless it is 32 bytes.
    public init?(seed: Data) {
        guard seed.count == 32 else { return nil }
        self.seed = seed
    }
    /// The address that belongs to it.
    public var id: PeerID {
        var raw = btm_id()
        btm_id_from_seed([UInt8](seed), &raw)
        return PeerID(raw)
    }

    /// Load the identity from the Keychain, creating it on first use. It never leaves this
    /// device and is readable in the background once the device was unlocked. Throws before that: then try again
    /// later, and do not take a new identity instead, because others would take you for somebody else.
    /// `service` is the name of the Keychain item. Another name gives another identity.
    public static func keychain(service: String = "bluetooth-messaging.identity") throws -> Identity {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                      kSecAttrAccount: "seed"]
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
        if status == errSecSuccess, let d = found as? Data, let id = Identity(seed: d) { return id }
        // Anything but "not found" (e.g. still locked) must not silently replace the identity.
        guard status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        let fresh = Identity()
        let add = SecItemAdd(query.merging([kSecValueData: fresh.seed,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
        guard add == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(add)) }
        return fresh
    }
}
