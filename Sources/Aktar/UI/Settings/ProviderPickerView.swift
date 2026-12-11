import SwiftUI

/// What "Connect Storage" / "Add Destination" picked.
enum ProviderPick {
    /// Cloudflare R2's quick setup, which makes the bucket and keys itself.
    case quickR2
    /// The destination form for this provider.
    case preset(ProviderPreset)
    /// "Import from ShareX, PicGo or uPic…".
    case importFile
}

/// The provider grid before the destination form: R2's quick setup on
/// top, then the S3-compatible providers and the other protocols.
struct ProviderPickerView: View {
    /// Shows the import link in the footer.
    var allowsImport = false
    let onPick: (ProviderPick) -> Void
    let onCancel: () -> Void

    private static let s3: [ProviderPreset] = [.amazonS3, .backblazeB2, .minIO, .digitalOceanSpaces, .customS3]

    private var others: [ProviderPreset] {
        ProviderPreset.addable.filter { $0 != .cloudflareR2 && !Self.s3.contains($0) }
    }

    private let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Connect Storage").font(AktarFont.Sheet.title)
                Text("Pick where Aktar uploads. You can add more destinations later.")
                    .font(AktarFont.Sheet.body)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    quickR2Card

                    groupTitle("S3-Compatible")
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(Self.s3, id: \.self) { preset in tile(preset) }
                    }

                    groupTitle("Other Protocols")
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(others, id: \.self) { preset in tile(preset) }
                    }

                    noStorageCard
                }
                .padding(16)
            }

            Divider()
            HStack {
                if allowsImport {
                    Button("Import from ShareX, PicGo or uPic\u{2026}") { onPick(.importFile) }
                        .buttonStyle(.link)
                }
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(width: 520, height: 580)
    }

    private func groupTitle(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }

    private var quickR2Card: some View {
        Button { onPick(.quickR2) } label: {
            HStack(spacing: 12) {
                Text(verbatim: "R2")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color(red: 0.66, green: 0.29, blue: 0.0))
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.96, green: 0.50, blue: 0.13).opacity(0.16)))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: "Cloudflare R2").font(.system(size: 13, weight: .semibold))
                        Text("Quick setup")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(AktarColor.signalTextOnSoft)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(AktarColor.signalSoft))
                    }
                    Text("Free up to 10 GB. Aktar makes the bucket and keys with one API token.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(12)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: AktarRadius.card).fill(AktarColor.signalSoft.opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: AktarRadius.card).strokeBorder(AktarColor.signal.opacity(0.5)))
        }
        .buttonStyle(.plain)
    }

    private func tile(_ preset: ProviderPreset) -> some View {
        Button { onPick(.preset(preset)) } label: {
            VStack(spacing: 6) {
                Image(systemName: preset.symbolName)
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                    .frame(height: 20)
                Text(verbatim: preset.displayName)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 62)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: AktarRadius.card).fill(Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: AktarRadius.card).strokeBorder(Color.primary.opacity(0.1)))
        }
        .buttonStyle(.plain)
    }

    private var noStorageCard: some View {
        Button { onPick(.quickR2) } label: {
            HStack(spacing: 10) {
                Image(systemName: "sparkles").foregroundStyle(AktarColor.signal)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Don\u{2019}t have storage yet?").font(.system(size: 12, weight: .semibold))
                    Text("Create a free Cloudflare R2 bucket step by step.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .contentShape(Rectangle())
            .overlay(RoundedRectangle(cornerRadius: AktarRadius.card).strokeBorder(Color.primary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        }
        .buttonStyle(.plain)
    }
}
