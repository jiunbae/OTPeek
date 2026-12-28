import Foundation

/// Reads a backup the user picked or opened, and says why when it cannot be read.
enum BackupFile {
    struct Unreadable: Error, Equatable {
        let message: String
    }

    static func read(_ url: URL) -> Result<Data, Unreadable> {
        // Files from outside the sandbox can only be read inside this scope.
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            return .success(try Data(contentsOf: url))
        } catch {
            return .failure(unreadable(error))
        }
    }

    /// What a file picker returned. `nil` when nothing was picked.
    static func read(picked result: Result<[URL], Error>) -> Result<Data, Unreadable>? {
        switch result {
        case .success(let urls): return urls.first.map(read)
        case .failure(CocoaError.userCancelled): return nil
        case .failure(let error): return .failure(unreadable(error))
        }
    }

    private static func unreadable(_ error: Error) -> Unreadable {
        Unreadable(message: "The selected backup file could not be read: \(error.localizedDescription)")
    }
}
