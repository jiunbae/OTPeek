import Foundation

/// The QR codes of one Google Authenticator export added so far. A large export is split into
/// several codes, and closing the screen after the first one would leave accounts behind.
struct ExportCodes {
    private var texts: Set<String> = []
    private var numbers: Set<UInt32> = []
    private var total: UInt32 = 1
    private var exportId: Int32?

    /// The vault skips accounts it already has, but the user should hear that nothing was new.
    func contains(_ text: String) -> Bool { texts.contains(text) }

    /// Call after `text` was added. Returns what is still missing, or nil when nothing is.
    mutating func add(_ text: String) -> String? {
        guard let code = exportQrCode(uri: text), code.total > 1 else { return nil }
        // A code from another export starts a new count.
        if code.exportId != exportId || code.total != total || numbers.contains(code.number) { numbers = [] }
        exportId = code.exportId
        total = code.total
        texts.insert(text)
        numbers.insert(code.number)
        let left = Int(total) - numbers.count
        guard left > 0 else { return nil }
        return "Added \(Self.accounts(code)) from QR code \(code.number) of \(total). "
            + (left == 1 ? "1 more code has the rest of your accounts." : "\(left) more codes have the rest of your accounts.")
    }

    static let alreadyAdded = "This QR code was already added. Go to the next code in Google Authenticator."

    /// What to expect from a code before it is added.
    static func summary(_ text: String) -> String {
        guard let code = exportQrCode(uri: text) else { return "May contain several accounts" }
        return code.total > 1 ? "QR code \(code.number) of \(code.total), \(accounts(code))" : accounts(code)
    }

    private static func accounts(_ code: ExportQrCode) -> String {
        "\(code.accounts) account\(code.accounts == 1 ? "" : "s")"
    }
}
