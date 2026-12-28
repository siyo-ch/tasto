import SwiftUI

struct LicenseButtonStyle: ButtonStyle {
    let palette: TastoPalette
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(palette.isDark ? Color.black : Color.white)
            .fixedSize()
            .padding(.horizontal, 15)
            .frame(height: 28)
            .background(palette.textPrimary, in: Capsule())
            .contentShape(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

struct BuyLicenseLink: View {
    let palette: TastoPalette
    @Environment(\.locale) private var locale

    var body: some View {
        Link(destination: URL(string: "https://tasto.dev/#pricing")!) {
            HStack(spacing: 4) {
                Text(L10n(locale: locale).buyKey)
                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(palette.textSecondary)
        }
        .buttonStyle(.plain)
    }
}

struct ActivationSheet: View {
    @ObservedObject var license: LicenseManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var failure: LicenseFailure?
    @FocusState private var focused: Bool

    private var canSubmit: Bool {
        !license.busy && !license.configurationMissing && !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let palette = TastoPalette(colorScheme: colorScheme, reduceTransparency: reduceTransparency)
        let l10n = L10n(locale: locale)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Image(systemName: "key.horizontal").foregroundStyle(palette.accent)
                    Text(l10n.enterKey)
                }
                .font(.system(size: 17, weight: .semibold))
                Text(l10n.activationHint)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    SecureField(l10n.keyPlaceholder, text: $key)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .focused($focused)
                        .onSubmit(submit)
                        .onChange(of: key) { _, _ in failure = nil }
                    Button(l10n.pasteKey) {
                        if let value = NSPasteboard.general.string(forType: .string) { key = value }
                        focused = true
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.accent)
                }
                .disabled(license.busy || license.configurationMissing)
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(palette.sectionFill, in: shape)
                .overlay(shape.strokeBorder(focused ? palette.accentTint : palette.hairline, lineWidth: 1)
                    .allowsHitTesting(false))

                if let error = license.configurationMissing ? LicenseFailure.configuration : failure {
                    Text(l10n.licenseError(error))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.destructive)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 14) {
                BuyLicenseLink(palette: palette)
                Spacer()
                Button(l10n.cancel) { dismiss() }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .disabled(license.busy)
                Button(license.busy ? l10n.activating : l10n.activate, action: submit)
                    .buttonStyle(LicenseButtonStyle(palette: palette))
                    .disabled(!canSubmit)
            }
        }
        .padding(24)
        .frame(width: 408)
        .background(palette.windowTint)
        .foregroundStyle(palette.textPrimary)
        .tint(palette.accentTint)
        .interactiveDismissDisabled(license.busy)
        .transaction { if reduceMotion { $0.animation = nil } }
        .onAppear { focused = true }
        .onDisappear { key = "" }
    }

    private func submit() {
        guard canSubmit else { return }
        failure = nil
        Task {
            do {
                try await license.activate(key)
                key = ""
                dismiss()
            } catch {
                failure = error as? LicenseFailure ?? .service
                focused = true
            }
        }
    }
}
