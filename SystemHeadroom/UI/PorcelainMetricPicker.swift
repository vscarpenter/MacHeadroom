import SwiftUI

/// Segmented tab picker for the Porcelain Native popover. Exposes `.isTabBar`
/// and `.isSelected` traits for VoiceOver, follows macOS Keyboard navigation
/// for tab focus, and supports Left/Right arrow-key navigation with a visible
/// focus ring when keyboard-focused.
struct PorcelainMetricPicker: View {
  @Binding var selection: PopoverTab
  let palette: PorcelainPalette
  @FocusState private var focusedTab: PopoverTab?
  @Environment(\.layoutDirection) private var layoutDirection
  @ScaledMetric(relativeTo: .body) private var tabHeight: CGFloat = 34

  var body: some View {
    HStack(spacing: 0) {
      ForEach(PopoverTab.allCases) { metric in
        let isSelected = selection == metric
        let isFocused = focusedTab == metric
        Button {
          selection = metric
        } label: {
          Text(metric.rawValue)
            .font(.body.weight(isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? palette.accent : palette.textSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .frame(maxWidth: .infinity)
            .frame(height: tabHeight)
            .background {
              if isSelected {
                RoundedRectangle(cornerRadius: 8)
                  .fill(palette.controlSelected)
                  .overlay {
                    RoundedRectangle(cornerRadius: 8)
                      .stroke(palette.controlBorder, lineWidth: 1)
                  }
                  .shadow(color: palette.controlShadowAmbient, radius: 4, y: 2)
                  .shadow(color: palette.controlShadowDirect, radius: 1, y: 1)
              }
            }
            .overlay {
              if isFocused {
                RoundedRectangle(cornerRadius: 8)
                  .stroke(palette.focusRing, lineWidth: 2)
              }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .focused($focusedTab, equals: metric)
        .onKeyPress(.leftArrow) {
          moveSelection(by: -1)
          return .handled
        }
        .onKeyPress(.rightArrow) {
          moveSelection(by: 1)
          return .handled
        }
        .accessibilityLabel(metric.rawValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityRemoveTraits(isSelected ? [] : .isSelected)
      }
    }
    .padding(4)
    .background(
      palette.controlTrack,
      in: RoundedRectangle(cornerRadius: 11)
    )
    .overlay {
      RoundedRectangle(cornerRadius: 11)
        .stroke(palette.borderSubtle, lineWidth: 1)
    }
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(.isTabBar)
    .accessibilityLabel("Metric")
  }

  private func moveSelection(by delta: Int) {
    let tabs = PopoverTab.allCases
    let current = focusedTab ?? selection
    guard let index = tabs.firstIndex(of: current) else { return }
    let direction = layoutDirection == .rightToLeft ? -1 : 1
    let next = tabs[(index + (delta * direction) + tabs.count) % tabs.count]
    selection = next
    focusedTab = next
  }
}
