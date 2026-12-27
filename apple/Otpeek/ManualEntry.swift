import Foundation

/// What is typed into the manual add form, and why it cannot be added yet.
/// Messages never repeat any part of the secret.
struct ManualEntry {
    var accountName: String
    var secretKey: String

    enum SecretProblem: Equatable {
        case missing, wrongCharacters, incomplete

        var message: String {
            switch self {
            case .missing: "Enter the secret key."
            case .wrongCharacters: "Secret keys contain only the letters A–Z and the numbers 2–7."
            case .incomplete: "This secret key is incomplete or has a typo. Check it against the original."
            }
        }
    }

    /// Services often show the secret in groups, separated by spaces or hyphens.
    var cleanedSecret: String {
        secretKey.filter { !$0.isWhitespace && $0 != "-" }
    }

    var nameProblem: String? { Self.nameProblem(accountName) }

    static func nameProblem(_ name: String) -> String? {
        name.allSatisfy(\.isWhitespace) ? "Enter an account name." : nil
    }

    var secretProblem: SecretProblem? {
        let secret = cleanedSecret
        if secret.isEmpty { return .missing }
        // Checked before uppercasing, which turns some other letters into A–Z ("ß" into "SS").
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz234567=")
        if !secret.allSatisfy(allowed.contains) { return .wrongCharacters }
        // The vault has the last word, so nothing it would reject can be added.
        return validateSecret(secret: secret) ? nil : .incomplete
    }

    /// The first reason that "Add" cannot be used.
    var problem: String? { nameProblem ?? secretProblem?.message }
}
