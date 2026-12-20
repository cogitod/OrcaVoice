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
  func push(_ sample: Double) {
    lock.withLock { value += (sample - value) * (sample > value ? 0.65 : 0.23) }
  }
  var level: Double { lock.withLock { value } }
}

struct VoiceOrb: View {
  enum Mode { case idle, listening, processing, blocked }

  let mode: Mode
  var size: CGFloat = 36

  private static let mark: NSImage? = {
    #if ORCA_PREVIEW
      return NSImage(contentsOfFile: "../../resources/build/icon.png")
    #else
      return Bundle.main.image(forResource: "OrcaMark")
    #endif
  }()

  var body: some View {
    Group {
      if let mark = Self.mark {
        Image(nsImage: mark).resizable()
      } else {
        Image(systemName: "waveform")
      }
    }.frame(width: size, height: size)
      .overlay(alignment: .topTrailing) {
        if mode != .idle {
          Circle().fill(mode == .blocked ? Color.orange : Color.white)
            .frame(width: 7, height: 7)
        }
      }
  }
}

struct VoiceWave: View {
  let active: Bool
  @Environment(\.accessibilityReduceMotion) private var reduced
  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 24, paused: reduced || !active)) { tick in
      let t = active && !reduced ? tick.date.timeIntervalSinceReferenceDate * 5 : 0
      let level = active && !reduced ? Meter.shared.level : 0.35
      Canvas { context, size in
        let count = Int(size.width / 6)
        for i in 0..<count {
          let x = Double(i)
          let envelope = sin(.pi * x / Double(count))
          let signal = abs(sin(x * 0.63 + t) * cos(x * 0.19 - t))
          let h = 3 + (size.height - 3) * envelope * (0.22 + level * 0.78) * signal
          let rect = CGRect(x: x * 6 + 1, y: (size.height - h) / 2, width: 3, height: h)
          context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(.white))
        }
      }
    }.accessibilityHidden(true)
  }
}
