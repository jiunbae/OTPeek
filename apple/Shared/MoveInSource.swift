import Foundation

/// Where a person's codes are before they use OTPeek.
enum MoveInSource: String, Identifiable, CaseIterable {
    case googleAuthenticator, otherApp, nowhere
    var id: String { rawValue }

    var title: String {
        switch self {
        case .googleAuthenticator: "In Google Authenticator"
        case .otherApp: "In another app"
        case .nowhere: "I don’t have any yet"
        }
    }

    var detail: String {
        switch self {
        case .googleAuthenticator: "Bring them all over at once"
        case .otherApp: "Move them one website at a time"
        case .nowhere: "Set up your first website"
        }
    }

    var symbol: String {
        switch self {
        case .googleAuthenticator: "square.and.arrow.down.on.square"
        case .otherApp: "arrow.left.arrow.right"
        case .nowhere: "sparkles"
        }
    }

    var guideTitle: String {
        switch self {
        case .googleAuthenticator: "Move from Google Authenticator"
        case .otherApp: "Move from Another App"
        case .nowhere: "Your First Code"
        }
    }

    var steps: [String] {
        switch self {
        case .googleAuthenticator:
            ["Open Google Authenticator. Tap the menu, then **Transfer accounts**, then **Export accounts**.",
             "Select your accounts. It shows a QR code, or several if you have many.",
             Self.onThisDevice]
        case .otherApp:
            ["Sign in to the website and open its **security** settings. Look for “two-step verification” or “authenticator app”.",
             "Choose to **change** the authenticator app or set it up again. The website shows a new QR code.",
             "Add that QR code here, then type the code OTPeek shows into the website.",
             "Keep your old app until every website works here."]
        case .nowhere:
            ["On the website or app you want to protect, open its **security** settings.",
             "Turn on **two-step verification** and choose **authenticator app**. If it asks which app, OTPeek works wherever Google Authenticator does.",
             "It shows a QR code. Add it here, then type the 6-digit code OTPeek shows into the website."]
        }
    }

    private static var onThisDevice: String {
        #if os(iOS)
        "On this device, take a **screenshot** of each code. On another phone, keep it on the screen and scan it."
        #else
        "Take a **screenshot** of each code and send it to this Mac, for example with AirDrop."
        #endif
    }

    var note: String? {
        switch self {
        case .googleAuthenticator:
            "Your codes stay in Google Authenticator too. Delete the screenshot afterwards, because anyone who has it can make your codes."
        case .otherApp: nil
        case .nowhere: "Save the backup codes the website offers. They let you in if you lose this device."
        }
    }
}
