import SwiftUI

enum PorcelainSpacing {
  static let xs = 4.0
  static let sm = 8.0
  static let md = 16.0
  static let lg = 20.0
}

/// Semantic color and elevation tokens for the Porcelain Native skin.
/// Standard-contrast pairs meet WCAG AA (≥ 4.5:1 for text, ≥ 3.0:1 for
/// non-text indicator fills); `.increased` deepens borders, secondary text,
/// and the amber accent for macOS Increase Contrast. Dark mode omits drop
/// shadows in favor of subtle border rings per `.ui-craft/tokens.md`.
struct PorcelainPalette {
  let canvas: Color
  let raisedSurface: Color
  let textPrimary: Color
  let textSecondary: Color
  let borderSubtle: Color
  let accent: Color
  let indicatorTrack: Color
  let indicatorFill: Color
  let iconBorder: Color
  let iconShadowAmbient: Color
  let iconShadowDirect: Color
  let controlTrack: Color
  let controlSelected: Color
  let controlBorder: Color
  let controlShadowAmbient: Color
  let controlShadowDirect: Color
  let focusRing: Color

  init(colorScheme: ColorScheme, contrast: ColorSchemeContrast = .standard) {
    let increased = contrast == .increased
    focusRing = Color.accentColor
    if colorScheme == .dark {
      canvas = Color(red: 0.09, green: 0.09, blue: 0.095)
      raisedSurface = Color.white.opacity(increased ? 0.12 : 0.07)
      textPrimary = increased ? .white : Color(red: 0.98, green: 0.96, blue: 0.92)
      textSecondary =
        increased
        ? Color(red: 0.84, green: 0.82, blue: 0.78)
        : Color(red: 0.70, green: 0.68, blue: 0.64)
      borderSubtle = Color.white.opacity(increased ? 0.32 : 0.10)
      accent =
        increased
        ? Color(red: 0.98, green: 0.72, blue: 0.38)
        : Color(red: 0.93, green: 0.62, blue: 0.28)
      indicatorTrack = Color.white.opacity(increased ? 0.18 : 0.12)
      indicatorFill = Color.white.opacity(increased ? 0.78 : 0.48)
      iconBorder = Color.white.opacity(increased ? 0.38 : 0.12)
      iconShadowAmbient = .clear
      iconShadowDirect = .clear
      controlTrack = Color.white.opacity(increased ? 0.08 : 0.05)
      controlSelected = Color.white.opacity(increased ? 0.18 : 0.11)
      controlBorder = Color.white.opacity(increased ? 0.45 : 0.12)
      controlShadowAmbient = .clear
      controlShadowDirect = .clear
    } else {
      canvas = Color(red: 0.985, green: 0.972, blue: 0.95)
      raisedSurface =
        increased
        ? Color(red: 0.94, green: 0.915, blue: 0.88)
        : Color(red: 0.965, green: 0.945, blue: 0.915)
      textPrimary = increased ? .black : Color(red: 0.12, green: 0.125, blue: 0.135)
      textSecondary =
        increased
        ? Color(red: 0.24, green: 0.25, blue: 0.26)
        : Color(red: 0.37, green: 0.38, blue: 0.39)
      borderSubtle = Color.black.opacity(increased ? 0.32 : 0.08)
      accent =
        increased
        ? Color(red: 0.48, green: 0.22, blue: 0.0)
        : Color(red: 0.64, green: 0.31, blue: 0.0)
      indicatorTrack = Color.black.opacity(increased ? 0.16 : 0.08)
      indicatorFill = Color.black.opacity(increased ? 0.76 : 0.48)
      iconBorder = Color.black.opacity(increased ? 0.38 : 0.10)
      iconShadowAmbient = Color.black.opacity(0.07)
      iconShadowDirect = Color.black.opacity(0.05)
      controlTrack = Color.black.opacity(increased ? 0.08 : 0.04)
      controlSelected = increased ? .white : Color.white.opacity(0.80)
      controlBorder = Color.black.opacity(increased ? 0.45 : 0.10)
      controlShadowAmbient = Color.black.opacity(0.07)
      controlShadowDirect = Color.black.opacity(0.05)
    }
  }
}

/// Optical 32×32 well shared by app icons and SF Symbols in Porcelain rows.
struct PorcelainIconWell<Content: View>: View {
  let palette: PorcelainPalette
  @ViewBuilder let content: () -> Content

  var body: some View {
    content()
      .frame(width: 32, height: 32)
      .background(palette.raisedSurface, in: RoundedRectangle(cornerRadius: 8))
      .overlay {
        RoundedRectangle(cornerRadius: 8)
          .stroke(palette.iconBorder, lineWidth: 1)
      }
      .shadow(color: palette.iconShadowAmbient, radius: 4, y: 2)
      .shadow(color: palette.iconShadowDirect, radius: 1, y: 1)
      .accessibilityHidden(true)
  }
}

/// Thin 3-point share indicator bar shared by Porcelain ranking and stat rows.
struct PorcelainShareBar: View {
  let fraction: Double
  let fill: Color
  let track: Color
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var clamped: Double {
    guard fraction.isFinite else { return 0 }
    return min(max(fraction, 0), 1)
  }

  var body: some View {
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        Capsule()
          .fill(track)

        Capsule()
          .fill(fill)
          .frame(width: proxy.size.width * clamped)
          .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: clamped)
      }
    }
    .frame(height: 3)
    .padding(.leading, 48)
    .accessibilityHidden(true)
  }
}
