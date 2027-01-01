#if DEBUG
import SwiftUI

// Canvas may enter through the executable. Keep the live app delegate and menu bar dormant.
struct PanelPreviewHost: App {
    var body: some Scene { Settings { EmptyView() } }
}

private struct DeviceListPreview: View {
    enum Mode { case selected, syncAll, single }

    private let coordinator: TastoCoordinator

    init(_ mode: Mode = .selected, latencyMs: Double? = 1) {
        let phone = PairedClassicDevice(address: "02-00-00-00-00-03", name: "siyo’s iPhone")
        let tablet = PairedClassicDevice(address: "02-00-00-00-00-02", name: "Siyo’s iPad pro")
        let tv = PairedClassicDevice(address: "02-00-00-00-00-01", name: "KD-65X9000F")
        coordinator = TastoCoordinator(
            previewDevices: [phone, tablet, tv],
            connected: mode == .single ? [tablet] : [phone, tablet],
            broadcast: mode == .syncAll,
            latencyMs: latencyMs
        )
    }

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            panel(.english)
            panel(.chinese)
            panel(.korean)
        }
        .padding(16)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func panel(_ language: AppLanguage) -> some View {
        var deck = coordinator.remoteDeck(.popover)
        deck.previewL10n = L10n(language: language)
        return deck.clipShape(.rect(cornerRadius: 16, style: .continuous))
    }
}

#Preview("Two connected   Light", traits: .sizeThatFitsLayout) {
    DeviceListPreview().preferredColorScheme(.light)
}

#Preview("Two connected   Dark", traits: .sizeThatFitsLayout) {
    DeviceListPreview().preferredColorScheme(.dark)
}

#Preview("Sync All   Light", traits: .sizeThatFitsLayout) {
    DeviceListPreview(.syncAll).preferredColorScheme(.light)
}

#Preview("Sync All   Dark", traits: .sizeThatFitsLayout) {
    DeviceListPreview(.syncAll, latencyMs: nil).preferredColorScheme(.dark)
}

#Preview("Single   Light", traits: .sizeThatFitsLayout) {
    DeviceListPreview(.single).preferredColorScheme(.light)
}

#Preview("Single   Dark", traits: .sizeThatFitsLayout) {
    DeviceListPreview(.single, latencyMs: nil).preferredColorScheme(.dark)
}

#Preview("No latency   Light", traits: .sizeThatFitsLayout) {
    DeviceListPreview(latencyMs: nil).preferredColorScheme(.light)
}

#Preview("Long latency   Dark", traits: .sizeThatFitsLayout) {
    DeviceListPreview(latencyMs: 12345).preferredColorScheme(.dark)
}
#endif
