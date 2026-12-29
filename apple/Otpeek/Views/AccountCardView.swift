import SwiftUI
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// One compact account row (list form). The OTP code is the emphasized element;
/// issuer/account are secondary; the countdown ring is a quiet cue. Click the
/// row to copy. Designed to sit inside a grouped container (see AccountListView).
struct AccountCardView: View {
    let account: OtpAccount
    @EnvironmentObject var appState: AppState
    @State private var copiedCode: String?
    @State private var showingCopyError = false
    @State private var copyError = ""
    @State private var showingEditSheet = false
    @State private var showingDeleteAlert = false
    @State private var hovering = false
    // 행 탭 시 코드 복사 여부(설정에서 끌 수 있음). 기본 ON.
    @AppStorage("autoClipboard") private var autoClipboard = true

    private var isCopied: Bool { copiedCode != nil }

    private var title: String {
        account.issuerText.isEmpty ? account.accountName : account.issuerText
    }

    var body: some View {
        HStack(spacing: 12) {
            // 탭-복사 영역은 아이콘·정보·코드까지만. ⋯ 오버플로 메뉴는 이 버튼 밖의
            // 형제 뷰로 두어, iOS 에서 카드 탭 제스처가 메뉴 버튼 탭을 삼키지 않게 한다.
            Button {
                if autoClipboard { copyCode() }
            } label: {
              HStack(spacing: 12) {
                AccountIconView(account: account, size: 34)
                    .accessibilityHidden(true)

                // Identity (secondary)
                VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if account.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 9))
                            .foregroundColor(.yellow)
                    }
                }
                if !account.issuerText.isEmpty {
                    Text(account.accountName)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Code (hero) + countdown. The whole row copies (see below);
            // on copy the ring swaps to a check so digits are never covered.
            OTPTick(account: account,
                    code: { appState.code(for: account, at: $0) ?? "------" }) { code, remaining, progress in
                let urgent = account.type == .totp && remaining < 10
                HStack(alignment: .top, spacing: 10) {
                    if isCopied {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 22))
                            .foregroundColor(.green)
                            .frame(width: 22, height: 22)
                            .accessibilityLabel("Copied")
                    } else if account.type == .totp {
                        CountdownRing(progress: progress, remaining: remaining, urgent: urgent, size: 22)
                            .accessibilityLabel("\(remaining) seconds left")
                    }
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(formatOtpCode(account.type == .hotp ? copiedCode ?? code : code))
                            .font(.system(.title3, design: .monospaced))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .speechSpellsOutCharacters()
                            .lineLimit(1)
                            .fixedSize()
                        if account.type == .totp {
                            // Always takes its place, at any text size, so that nothing moves when it appears.
                            (Text("next ") + Text(formatOtpCode(urgent ? nextCode(remaining) ?? "" : code)).speechSpellsOutCharacters())
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .fixedSize()
                                .opacity(urgent ? 1 : 0)
                                .accessibilityHidden(!urgent)
                        }
                    }
                }
                .padding(.vertical, -4)
            }
              .fixedSize()
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Overflow menu (quiet until hover on macOS)
            Menu {
                Button { copyCode() } label: {
                    Label(account.type == .hotp ? "Copy Code and Advance Counter" : "Copy Code",
                          systemImage: "doc.on.doc")
                }
                Button { showingEditSheet = true } label: { Label("Edit", systemImage: "pencil") }
                Button { appState.toggleFavorite(account) } label: {
                    Label(account.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                          systemImage: account.isFavorite ? "star.slash" : "star")
                }
                Divider()
                Button(role: .destructive) { showingDeleteAlert = true } label: {
                    Label("Delete", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.secondary)
                    #if os(iOS)
                    .frame(width: 44, height: 44)
                    #else
                    .frame(width: 22, height: 22)
                    #endif
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .accessibilityLabel("Options for \(title)")
            .fixedSize()
            #if os(iOS)
            // The touch area reaches into the space around the icon; the row keeps its size.
            .padding(EdgeInsets(top: -5, leading: -12, bottom: -5, trailing: -10))
            #else
            .opacity(hovering ? 1 : 0.6)
            #endif
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(rowHighlight)
        )
        .help(autoClipboard ? "Tap the code area to copy" : "Tap-to-copy is off (enable in Settings)")
        #if os(macOS)
        .onHover { hovering = $0
            if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        #endif
        .animation(.easeInOut(duration: 0.15), value: isCopied)
        .animation(.easeInOut(duration: 0.12), value: hovering)
        .sheet(isPresented: $showingEditSheet) {
            EditAccountView(account: account)
                .environmentObject(appState)
                .holdsMainAlerts(appState)
        }
        .alert("Couldn’t Copy Code", isPresented: $showingCopyError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(copyError)
        }
        .alert("Delete Account", isPresented: $showingDeleteAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { appState.deleteAccount(account) }
        } message: {
            Text("Are you sure you want to delete \(account.displayName)? This action cannot be undone.")
        }
    }

    /// The code that follows this one, for when there is too little time left to type it.
    private func nextCode(_ remaining: Int) -> String? {
        appState.code(for: account, at: Date().addingTimeInterval(TimeInterval(remaining) + 0.5))
    }

    private var rowHighlight: Color {
        if isCopied { return Color.green.opacity(0.14) }
        #if os(macOS)
        return hovering ? Color.secondary.opacity(0.10) : .clear
        #else
        return .clear
        #endif
    }

    private func copyCode() {
        do {
            let code = try appState.copyCodeToClipboard(accountID: account.id)
            withAnimation { copiedCode = code }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                if copiedCode == code {
                    withAnimation { copiedCode = nil }
                }
            }
        } catch {
            copyError = userMessage(for: error)
            showingCopyError = true
        }
    }
}

extension OtpStore {
    @discardableResult
    func copyCodeToClipboard(accountID: String) throws -> String {
        let code = try codeForCopy(accountID: accountID)
        guard copyToClipboard(code: code) else {
            if accounts.first(where: { $0.id == accountID })?.type == .hotp {
                throw OtpError.Backend(msg: "Could not write to the clipboard. Use the HOTP code \(formatOtpCode(code)).")
            }
            throw OtpError.Backend(msg: "Could not write to the clipboard.")
        }
        announce("Code copied")
        return code
    }
}

// MARK: - Preview

#Preview {
    VStack(spacing: 0) {
        AccountCardView(account: OtpAccount(issuer: "Google", accountName: "user@gmail.com", secretKey: "JBSWY3DPEHPK3PXP", isFavorite: true))
        Divider()
        AccountCardView(account: OtpAccount(issuer: "GitHub", accountName: "octocat", secretKey: "JBSWY3DPEHPK3PXP"))
    }
    .environmentObject(AppState())
    .padding()
    .frame(width: 420)
}
