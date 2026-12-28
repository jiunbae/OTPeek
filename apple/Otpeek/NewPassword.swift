import Foundation

/// The master password typed into the first screen, and why it cannot be used yet.
struct NewPassword {
    static let minimumLength = 8

    var password: String
    var confirmation: String

    var lengthProblem: String? {
        password.count < Self.minimumLength ? "Use at least \(Self.minimumLength) characters." : nil
    }

    /// What was typed the second time already differs. Not so while it is merely unfinished.
    var isMismatch: Bool { !password.hasPrefix(confirmation) }

    var confirmationProblem: String? {
        if isMismatch { return "The passwords don’t match." }
        // One thing at a time: the length comes first.
        return lengthProblem == nil && confirmation != password ? "Enter the password again." : nil
    }

    /// The first reason that the vault cannot be created.
    var problem: String? { lengthProblem ?? confirmationProblem }
}
