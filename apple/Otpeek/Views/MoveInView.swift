import SwiftUI

/// The answers to "Where are your codes now?".
struct MoveInChoices: View {
    let choose: (MoveInSource) -> Void

    var body: some View {
        VStack(spacing: 10) {
            ForEach(MoveInSource.allCases) { source in
                Button { choose(source) } label: {
                    HStack(spacing: 14) {
                        Image(systemName: source.symbol)
                            .font(.title3)
                            .foregroundStyle(.tint)
                            .frame(width: 30)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source.title).font(.headline)
                            Text(source.detail).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(0.12)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: 400)
    }
}

/// How to get a QR code out of the place the codes are in now, with the buttons that take it.
struct MoveInGuide: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let source: MoveInSource
    @State private var way: Way?

    /// These take the sheet's place, so closing them closes the sheet.
    private enum Way { case scan, image, manual }

    var body: some View {
        switch way {
        #if os(iOS)
        case .scan: QRScannerView()
        #else
        case .scan: QRImageImportView()
        #endif
        case .image: QRImageImportView(opensPhotos: true)
        case .manual: AddAccountView()
        case nil: guide
        }
    }

    private var guide: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(source.guideTitle)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    ForEach(Array(source.steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            Text("\(index + 1)")
                                .font(.subheadline.bold())
                                .foregroundStyle(.white)
                                .frame(width: 26, height: 26)
                                .background(Circle().fill(Color.accentColor))
                            Text(LocalizedStringKey(step))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if let note = source.note {
                        Label { Text(note).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "info.circle") }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(24)
                .frame(maxWidth: 520, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .bottom) { buttons }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Not Now") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(width: 460, height: 480)
        #endif
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            #if os(iOS)
            if source == .googleAuthenticator {
                primary("Choose the Screenshot", "photo.on.rectangle") { way = .image }
                secondary("Scan from Another Phone", "qrcode.viewfinder") { way = .scan }
            } else {
                primary("Scan the QR Code", "qrcode.viewfinder") { way = .scan }
                HStack(spacing: 10) {
                    secondary("Screenshot", "photo") { way = .image }
                    secondary("Type a Key", "keyboard") { way = .manual }
                }
            }
            #else
            primary("Import the QR Code", "qrcode.viewfinder") { way = .image }
            if source != .googleAuthenticator { secondary("Type a Key", "keyboard") { way = .manual } }
            #endif
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func primary(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol).frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
    }

    private func secondary(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol).lineLimit(1).frame(maxWidth: .infinity) }.buttonStyle(.bordered)
    }
}
