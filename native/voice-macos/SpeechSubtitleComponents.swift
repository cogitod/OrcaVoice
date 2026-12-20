//
//  SpeechSubtitleComponents.swift
//  BreathFlow
//
//  Reusable sub-components for the voice bar (split out of SpeechSubtitleView to
//  keep each file under the 300-line Swift limit): version chip, status pill,
//  and the bar button.
//

import AppKit
import SwiftUI

// MARK: - Version Browse Chip

struct VersionBrowseChip: View {
  @ObservedObject var model: Versions

  var body: some View {
    HStack(spacing: 6) {
      Button(action: model.goToPreviousVersion) {
        Image(systemName: "chevron.left")
          .font(.system(size: 9, weight: .bold))
          .foregroundStyle(
            model.activeVersionIndex > 0
              ? Theme.Colors.leaf
              : Theme.Colors.textTertiary.opacity(0.6))
      }
      .buttonStyle(.plain)

      .disabled(model.activeVersionIndex <= 0)

      Text("v\(model.activeVersionIndex + 1)/\(max(model.versions.count, 1))")
        .font(.system(size: 10, weight: .semibold, design: .monospaced))
        .foregroundStyle(
          model.isBrowsingHistory
            ? Theme.Colors.leaf
            : Theme.Colors.textSecondary)

      Button(action: model.goToNextVersion) {
        Image(systemName: "chevron.right")
          .font(.system(size: 9, weight: .bold))
          .foregroundStyle(
            model.activeVersionIndex < model.versions.count - 1
              ? Theme.Colors.leaf
              : Theme.Colors.textTertiary.opacity(0.6))
      }
      .buttonStyle(.plain)

      .disabled(model.activeVersionIndex >= model.versions.count - 1)

    }
    .padding(.horizontal, 8).padding(.vertical, 4)
    // Active/selected: brighten when browsing an older version (not the live draft).
    .background(Theme.Colors.surface.opacity(model.isBrowsingHistory ? 0.14 : 0.06))
    .clipShape(RoundedRectangle(cornerRadius: 8))
    .overlay(
      RoundedRectangle(cornerRadius: 8)
        .strokeBorder(
          Theme.Colors.leaf.opacity(model.isBrowsingHistory ? 0.40 : 0.16),
          lineWidth: model.isBrowsingHistory ? 1 : 0.5)
    )
    .animation(.easeInOut(duration: 0.15), value: model.isBrowsingHistory)

  }
}

// MARK: - Sub-components

struct StatePill: View {
  let label: String
  let dot: Color
  let active: Bool

  var body: some View {
    HStack(spacing: 5) {
      Circle().fill(dot).frame(width: 6, height: 6).opacity(active ? 1 : 0.8)
      Text(label)
        .font(.system(size: 10, weight: .semibold, design: .monospaced))
        .foregroundStyle(dot.opacity(0.85))
        .tracking(0.8)
    }
    .padding(.horizontal, 8).padding(.vertical, 4)
    .background(dot.opacity(0.08), in: Capsule())
    .overlay(Capsule().strokeBorder(dot.opacity(0.18), lineWidth: 0.5))
  }
}

// MARK: - Bar Button

enum BarButtonStyle { case primary, ghost, stop }

struct BarButton: View {
  let title: String
  let style: BarButtonStyle
  let action: () -> Void

  init(_ title: String, style: BarButtonStyle = .ghost, action: @escaping () -> Void) {
    self.title = title
    self.style = style
    self.action = action
  }

  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: style == .stop ? 5 : 0) {
        if style == .stop {
          RoundedRectangle(cornerRadius: 2)
            .fill(Color(hex: "#E8A020"))
            .frame(width: 7, height: 7)
        }
        Text(title)
          .font(
            .system(
              size: style == .primary ? 11 : 13,
              weight: style == .primary ? .medium : .regular)
          )
          .foregroundStyle(labelColor)
      }
      .padding(.horizontal, style == .primary ? 10 : 15)
      .padding(.vertical, style == .primary ? 4 : 6)
      .background(bgColor)
      .overlay(
        RoundedRectangle(cornerRadius: radius)
          .strokeBorder(borderColor, lineWidth: 1)
      )
      .clipShape(RoundedRectangle(cornerRadius: radius))
      .shadow(color: glowColor, radius: hovering ? 6 : 0)  // HTML: hover glow ring
    }
    .buttonStyle(PressScaleStyle())
    .onHover { hovering = $0 }

    .animation(.easeInOut(duration: 0.15), value: hovering)
  }

  private var radius: CGFloat { style == .primary ? 6 : 8 }

  private var glowColor: Color { .clear }

  private var labelColor: Color {
    switch style {
    case .primary: return Theme.Colors.background
    case .ghost: return Theme.Colors.textPrimary
    case .stop: return Color(hex: "#E8A020")
    }
  }

  private var bgColor: Color {
    switch style {
    case .primary: return Theme.Colors.leaf.opacity(hovering ? 0.85 : 1)
    case .ghost: return hovering ? Theme.Colors.surface.opacity(0.08) : .clear
    case .stop: return Color(hex: "#E8A020").opacity(0.10)
    }
  }

  private var borderColor: Color {
    switch style {
    case .primary: return Theme.Colors.leaf.opacity(0.28)
    case .ghost: return Theme.Colors.border.opacity(0.6)
    case .stop: return Color(hex: "#E8A020").opacity(0.28)
    }
  }
}

/// Brief scale dip on press — the only motion on a bar button. Spring back so it feels
/// physical without lingering. Applied to every BarButton.
struct PressScaleStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
      .animation(.spring(response: 0.18, dampingFraction: 0.7), value: configuration.isPressed)
  }
}

final class KeyablePanel: NSPanel {
  override var canBecomeKey: Bool { true }
}

struct WindowDragHandle: NSViewRepresentable {
  var onHover: (Bool) -> Void = { _ in }

  func makeNSView(context: Context) -> DragView {
    let view = DragView()
    view.onHover = onHover
    return view
  }

  func updateNSView(_ view: DragView, context: Context) { view.onHover = onHover }

  final class DragView: NSView {
    var onHover: (Bool) -> Void = { _ in }
    private var trackingAreaRef: NSTrackingArea?

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
      let area = NSTrackingArea(
        rect: bounds,
        options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }

    override func mouseDown(with event: NSEvent) {
      clearEditorFocus()
      NSCursor.closedHand.push()
      defer { NSCursor.pop() }
      window?.performDrag(with: event)
    }

    func clearEditorFocus() {
      window?.makeFirstResponder(nil)
    }
  }
}
enum Theme {
  enum Colors {
    static let leaf = Color(hex: "#f0f0f0"), background = Color(hex: "#0a0a0a"),
      surface = Color(hex: "#171717"), textPrimary = Color(hex: "#f0f0f0"),
      cyan = Color(hex: "#f0f0f0"), gold = Color(hex: "#E8A020")
    static let textSecondary = textPrimary.opacity(0.94), textTertiary = textPrimary.opacity(0.84),
      border = textPrimary.opacity(0.17)
  }
}
final class Versions: ObservableObject {
  @Published var versions = [""]
  @Published var activeVersionIndex = 0
  var isBrowsingHistory: Bool { activeVersionIndex < versions.count - 1 }
  var apply: ((String) -> Void)?
  func reset(_ draft: String) {
    versions = [draft]
    activeVersionIndex = 0
  }
  func record(_ text: String) {
    guard versions[activeVersionIndex] != text else { return }
    versions = Array((versions.prefix(activeVersionIndex + 1) + [text]).suffix(32))
    activeVersionIndex = versions.count - 1
  }
  func goToPreviousVersion() { move(-1) }
  func goToNextVersion() { move(1) }
  func move(_ amount: Int) {
    let next = activeVersionIndex + amount
    guard versions.indices.contains(next) else { return }
    activeVersionIndex = next
    apply?(versions[next])
  }
}
