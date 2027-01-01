import SwiftUI

/// Slim floating HUD ticker shown when the user pins System Headroom and
/// collapses it to Compact HUD mode (useful during long builds or renders).
struct CompactHUDView: View {
  let store: MonitorStore
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @Environment(\.locale) private var locale

  private var palette: PorcelainPalette {
    PorcelainPalette(colorScheme: colorScheme, contrast: colorSchemeContrast)
  }

  private var cpuText: String {
    ValueFormatting.percent(store.systemSummary.cpuPercent)
  }

  private var memoryHeadroomText: String {
    guard
      let pct = ValueFormatting.headroomPercent(
        used: Double(store.systemSummary.memoryUsedBytes),
        capacity: Double(store.systemSummary.memoryTotalBytes))
    else { return "—" }
    return "\(pct)%"
  }

  private var pressureDotColor: Color {
    switch store.systemSummary.memoryPressure {
    case .normal: .green
    case .warning: .orange
    case .critical: .red
    case nil: .secondary
    }
  }

  var body: some View {
    HStack(spacing: 9) {
      Image("MenuBarGlyph")
        .renderingMode(.template)
        .resizable()
        .scaledToFit()
        .frame(width: 14, height: 14)
        .foregroundStyle(palette.accent)
        .accessibilityHidden(true)

      hudPill(label: "CPU", value: cpuText)

      Divider()
        .frame(height: 16)

      HStack(spacing: 5) {
        Circle()
          .fill(pressureDotColor)
          .frame(width: 6, height: 6)
          .accessibilityHidden(true)
        hudPill(label: "MEM", value: memoryHeadroomText)
      }

      if let net = store.networkThroughput {
        Divider()
          .frame(height: 16)
        hudPill(
          label: "NET",
          value: "↓\(ValueFormatting.networkRate(net.downloadBytesPerSecond))")
      } else if let power = store.power {
        Divider()
          .frame(height: 16)
        hudPill(label: "BAT", value: "\(power.chargePercent)%")
      } else if let temp = TemperaturePresentation.label(
        celsius: store.temperature?.cpuCelsius, locale: locale)
      {
        Divider()
          .frame(height: 16)
        hudPill(label: "TEMP", value: temp)
      }

      Spacer(minLength: 4)

      Button {
        store.isCompactHUD = false
      } label: {
        Image(systemName: "rectangle.expand.vertical")
          .font(.system(size: 12, weight: .medium))
          .frame(width: 24, height: 24)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(palette.textSecondary)
      .help("Expand pinned window")
      .accessibilityLabel("Expand pinned window")

      Button {
        store.isCompactHUD = false
        store.isPinned = false
      } label: {
        Image(systemName: "pin.slash")
          .font(.system(size: 12, weight: .medium))
          .frame(width: 24, height: 24)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(palette.accent)
      .help("Unpin window (⌘P)")
      .accessibilityLabel("Unpin window")
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .frame(width: 400, height: 46)
    .background(store.usesPorcelainAppearance ? AnyShapeStyle(palette.canvas) : AnyShapeStyle(.regularMaterial))
    .foregroundStyle(palette.textPrimary)
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(palette.borderSubtle, lineWidth: 1)
    }
  }

  private func hudPill(label: String, value: String) -> some View {
    HStack(spacing: 4) {
      Text(label)
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(palette.textSecondary)
        .lineLimit(1)
        .fixedSize()
      Text(value)
        .font(.system(size: 12, weight: .semibold, design: .rounded))
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }
  }
}
