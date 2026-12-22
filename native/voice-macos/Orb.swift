import Foundation
// Adapted from BreathFlow VoiceOrb. Copyright 2026 Cogito Innovation.
// This OrcaVoice adaptation is distributed under the MIT license.
import SwiftUI

extension Color {
  init(hex: String) {
    let value = Int(hex.dropFirst(), radix: 16) ?? 0
    self.init(
      red: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255,
      blue: Double(value & 255) / 255)
  }
}

// The audio callback publishes a scalar. Never retain audio buffers for the UI.
final class Meter: @unchecked Sendable {
  static let shared = Meter()
  private let lock = NSLock()
  private var value = 0.0
  private var range = (1.0,0.0,0)
  func take() -> (Double,Double,Int) {
    lock.withLock {
      defer { range = (1,0,0) }
      return range
    }
  }
  func push(_ sample: Double) {
    guard sample.isFinite else { return }
    lock.withLock { range = (min(range.0,sample),max(range.1,sample),range.2+1); value += (sample - value) * (sample > value ? 0.65 : 0.23) }
  }
  var level: Double { lock.withLock { value } }
}

struct VoiceOrb: View {
  enum Mode { case idle, listening, processing, blocked }

  let mode: Mode
  var size: CGFloat = 36

  @State private var animate = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if mode == .listening && !reduceMotion {
      TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { _ in
        let level = CGFloat(Meter.shared.level)
        orb(brightness: 0)
          .scaleEffect(1 + 0.14 * level)
          .overlay(
            Circle()
              .strokeBorder(
                Color(hex: "#5BAD6F").opacity(0.15 + 0.45 * level),
                lineWidth: 1 + 4 * level
              )
              .scaleEffect(1 + 0.30 * level)
          )
          .frame(width: size, height: size)
      }
    } else {
      orb(brightness: mode == .processing && !reduceMotion && animate ? 0.12 : 0)
        .frame(width: size, height: size)
        .animation(loop, value: animate)
        .onAppear { animate = (mode == .processing) }
        .onChange(of: mode) { animate = (mode == .processing) }
    }
  }

  private func orb(brightness: Double) -> some View {
    Circle()
      .fill(
        RadialGradient(
          gradient: Gradient(stops: [
            .init(color: gradient.0, location: 0),
            .init(color: gradient.1, location: 0.58),
            .init(color: gradient.2, location: 1),
          ]),
          center: UnitPoint(x: 0.35, y: 0.32),
          startRadius: 1,
          endRadius: size * 0.62)
      )
      .overlay(Circle().strokeBorder(ring, lineWidth: 1))
      .brightness(brightness)
  }

  /// HTML .orb.idle / .orb.listening / .orb.processing radial stops.
  private var gradient: (Color, Color, Color) {
    switch mode {
    case .blocked: return (Color(hex: "#ffe3a4"), Color(hex: "#e6a249"), Color(hex: "#98531e"))
    case .idle: return (Color(hex: "#3d7a50"), Color(hex: "#1a3d25"), Color(hex: "#0f2318"))
    case .listening: return (Color(hex: "#7dd89a"), Color(hex: "#4BAF68"), Color(hex: "#2d7040"))
    case .processing: return (Color(hex: "#b0e0c0"), Color(hex: "#6abf85"), Color(hex: "#3d7a50"))
    }
  }

  private var ring: Color {
    mode == .blocked
      ? Color.orange
      : mode == .idle ? Color(hex: "#2d5a3d").opacity(0.65) : Color(hex: "#5BAD6F").opacity(0.4)
  }

  private var loop: Animation? {
    switch mode {
    case .blocked, .idle, .listening: return nil  // listening is amplitude-driven above
    case .processing: return .easeInOut(duration: 1.2).repeatForever(autoreverses: true)
    }
  }
}
