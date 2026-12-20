//
//  SpeechSubtitleReviewTextView.swift
//  BreathFlow
//
//  AppKit editor with measured document height and reliable nonactivating-panel focus.
//

import AppKit
import SwiftUI

struct SpeechSubtitleReviewTextView: NSViewRepresentable {
  @Binding var text: String
  @Binding var isFocused: Bool
  @Binding var selectedRange: NSRange
  let height: CGFloat
  let onUserIntent: () -> Void
  let onMeasuredHeight: (CGFloat) -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(
      text: $text, isFocused: $isFocused, selectedRange: $selectedRange,
      onUserIntent: onUserIntent, onMeasuredHeight: onMeasuredHeight)
  }

  func makeNSView(context: Context) -> EditorScrollView {
    let scrollView = EditorScrollView()
    let textView = scrollView.textView
    textView.delegate = context.coordinator
    scrollView.onLayout = { [weak coordinator = context.coordinator] textView in
      coordinator?.reportDocumentHeight(textView)
    }
    textView.onUserIntent = context.coordinator.onUserIntent
    textView.onFocusIntent = { [weak coordinator = context.coordinator] in
      coordinator?.requestUserFocus()
    }
    textView.onWindowAttached = { [weak coordinator = context.coordinator, weak textView] in
      guard let textView else { return }
      coordinator?.reconcileFocus(
        for: textView, requested: coordinator?.isFocused.wrappedValue == true)
    }
    textView.drawsBackground = false
    textView.backgroundColor = .clear
    textView.font = .systemFont(ofSize: 15, weight: .regular)
    textView.textContainerInset = NSSize(width: 0, height: 5)
    textView.textContainer?.lineFragmentPadding = 0
    textView.isRichText = false
    textView.importsGraphics = false
    textView.allowsUndo = true
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.isAutomaticTextReplacementEnabled = false
    textView.isContinuousSpellCheckingEnabled = false
    textView.textColor = primaryTextColor
    textView.insertionPointColor = NSColor(calibratedRed: 0.36, green: 0.68, blue: 0.44, alpha: 1)
    return scrollView
  }

  func updateNSView(_ scrollView: EditorScrollView, context: Context) {
    let textView = scrollView.textView
    context.coordinator.text = $text
    context.coordinator.isFocused = $isFocused
    context.coordinator.selectedRange = $selectedRange
    context.coordinator.onUserIntent = onUserIntent
    context.coordinator.onMeasuredHeight = onMeasuredHeight
    textView.onUserIntent = onUserIntent
    textView.onFocusIntent = { [weak coordinator = context.coordinator] in
      coordinator?.requestUserFocus()
    }

    if textView.string != text && !textView.hasMarkedText() {
      let requestedSelection = selectedRange
      context.coordinator.isApplyingProgrammaticUpdate = true
      let restored = Self.replaceText(text, in: textView, selectedRange: requestedSelection)
      context.coordinator.isApplyingProgrammaticUpdate = false
      context.coordinator.publishSelection(restored, replacing: requestedSelection)
    }
    textView.isEditable = true
    textView.isSelectable = true
    textView.textColor = primaryTextColor
    scrollView.updateDocumentLayout()
    // NSTextView does not send textDidChange for streamed/programmatic assignments.
    context.coordinator.reportDocumentHeight(textView)

    context.coordinator.reconcileFocus(for: textView, requested: isFocused)
  }

  @discardableResult
  static func replaceText(_ text: String, in textView: NSTextView, selectedRange: NSRange)
    -> NSRange
  {
    textView.string = text
    let restored = clamp(selectedRange, toUTF16Length: (text as NSString).length)
    textView.setSelectedRange(restored)
    textView.scrollRangeToVisible(restored)
    return restored
  }

  static func clamp(_ range: NSRange, toUTF16Length length: Int) -> NSRange {
    let location = min(max(range.location, 0), length)
    return NSRange(location: location, length: min(max(range.length, 0), length - location))
  }

  final class EditorScrollView: NSScrollView {
    let textView = ReviewTextView()
    var onLayout: ((NSTextView) -> Void)?

    init() {
      super.init(frame: .zero)
      drawsBackground = false
      backgroundColor = .clear
      borderType = .noBorder
      autohidesScrollers = true
      hasHorizontalScroller = false
      hasVerticalScroller = false
      documentView = textView
      textView.minSize = NSSize(width: 0, height: 0)
      textView.maxSize = NSSize(
        width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
      textView.isVerticallyResizable = true
      textView.isHorizontallyResizable = false
      textView.autoresizingMask = [.width]
      textView.textContainer?.widthTracksTextView = true
      textView.textContainer?.heightTracksTextView = false
    }

    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
      super.layout()
      updateDocumentLayout()
      onLayout?(textView)
    }

    func updateDocumentLayout() {
      let width = contentSize.width
      guard width > 0 else { return }
      if abs(textView.frame.width - width) > 0.5 {
        textView.setFrameSize(NSSize(width: width, height: textView.frame.height))
      }
      let documentHeight = ceil(textView.documentHeight)
      let frameHeight = max(documentHeight, contentSize.height)
      if abs(textView.frame.height - frameHeight) > 0.5 {
        textView.setFrameSize(NSSize(width: width, height: frameHeight))
      }
      hasVerticalScroller = documentHeight > contentSize.height + 1
      if !hasVerticalScroller {
        contentView.scroll(to: .zero)
        reflectScrolledClipView(contentView)
      }
    }
  }

  final class ReviewTextView: NSTextView {
    var onUserIntent: () -> Void = {}
    var onFocusIntent: () -> Void = {}
    var onWindowAttached: () -> Void = {}

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil { onWindowAttached() }
    }

    override func mouseDown(with event: NSEvent) {
      // A nonactivating panel deliberately leaves the target app active. Once the user
      // explicitly clicks the draft, however, BreathFlow must own keyboard dispatch or
      // the selection moves while subsequent typing continues into the target app.
      claimEditorFocus()
      onUserIntent()
      super.mouseDown(with: event)
    }

    func claimEditorFocus() {
      onFocusIntent()
      NSApp.activate()
      window?.makeKey()
      window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
      onUserIntent()
      super.keyDown(with: event)
    }
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var text: Binding<String>
    var isFocused: Binding<Bool>
    var selectedRange: Binding<NSRange>
    var onUserIntent: () -> Void
    var onMeasuredHeight: (CGFloat) -> Void
    private var focusRequest = 0
    private var focusPending = false
    private var lastDocumentHeight: CGFloat = 0
    fileprivate var isApplyingProgrammaticUpdate = false

    init(
      text: Binding<String>, isFocused: Binding<Bool>, selectedRange: Binding<NSRange>,
      onUserIntent: @escaping () -> Void, onMeasuredHeight: @escaping (CGFloat) -> Void
    ) {
      self.text = text
      self.isFocused = isFocused
      self.selectedRange = selectedRange
      self.onUserIntent = onUserIntent
      self.onMeasuredHeight = onMeasuredHeight
    }

    func textDidBeginEditing(_ notification: Notification) {
      if !isApplyingProgrammaticUpdate { isFocused.wrappedValue = true }
    }

    func textDidEndEditing(_ notification: Notification) {
      if !isApplyingProgrammaticUpdate { isFocused.wrappedValue = false }
    }

    func textDidChange(_ notification: Notification) {
      guard let textView = notification.object as? NSTextView else { return }
      let value = textView.string
      text.wrappedValue = value
      reportDocumentHeight(textView)
    }

    func reportDocumentHeight(_ textView: NSTextView) {
      guard textView.bounds.width > 0 else { return }
      let next = ceil(textView.documentHeight)
      guard abs(next - lastDocumentHeight) > 0.5 else { return }
      lastDocumentHeight = next
      DispatchQueue.main.async { [weak self] in self?.onMeasuredHeight(next) }
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      guard !isApplyingProgrammaticUpdate else { return }
      guard let textView = notification.object as? NSTextView else { return }
      selectedRange.wrappedValue = textView.selectedRange()
    }

    func publishSelection(_ range: NSRange, replacing previous: NSRange) {
      guard previous != range else { return }
      DispatchQueue.main.async { [weak self] in
        guard self?.selectedRange.wrappedValue == previous else { return }
        self?.selectedRange.wrappedValue = range
      }
    }

    func reconcileFocus(for textView: NSTextView, requested: Bool) {
      guard requested else {
        focusRequest += 1
        focusPending = false
        if textView.window?.firstResponder === textView {
          isApplyingProgrammaticUpdate = true
          textView.window?.makeFirstResponder(nil)
          isApplyingProgrammaticUpdate = false
        }
        return
      }
      guard textView.window?.firstResponder !== textView, !focusPending else { return }
      focusRequest += 1
      focusPending = true
      let request = focusRequest
      attemptFocus(textView, request: request, retries: 3)
    }

    func requestUserFocus() {
      focusRequest += 1
      focusPending = false
      if !isFocused.wrappedValue { isFocused.wrappedValue = true }
    }

    private func attemptFocus(_ textView: NSTextView, request: Int, retries: Int) {
      DispatchQueue.main.asyncAfter(deadline: .now() + (retries == 3 ? 0 : 0.04)) {
        [weak self, weak textView] in
        guard let self, let textView, request == self.focusRequest,
          self.isFocused.wrappedValue
        else { return }
        guard let window = textView.window else {
          if retries > 0 {
            self.attemptFocus(textView, request: request, retries: retries - 1)
          } else {
            self.focusPending = false
          }
          return
        }
        let range = SpeechSubtitleReviewTextView.clamp(
          self.selectedRange.wrappedValue,
          toUTF16Length: (textView.string as NSString).length)
        self.isApplyingProgrammaticUpdate = true
        textView.setSelectedRange(range)
        let focused = window.makeFirstResponder(textView)
        self.isApplyingProgrammaticUpdate = false
        if focused {
          self.focusPending = false
        } else if retries > 0 {
          self.attemptFocus(textView, request: request, retries: retries - 1)
        } else {
          self.focusPending = false
        }
      }
    }
  }
}

extension NSTextView {
  fileprivate var documentHeight: CGFloat {
    guard let layoutManager, let textContainer else { return bounds.height }
    layoutManager.ensureLayout(for: textContainer)
    let used = layoutManager.usedRect(for: textContainer).maxY
    let trailingLine =
      layoutManager.extraLineFragmentTextContainer === textContainer
      ? layoutManager.extraLineFragmentRect.maxY : 0
    return max(used, trailingLine) + textContainerInset.height * 2
  }
}

private let primaryTextColor = NSColor(
  calibratedRed: 232.0 / 255.0, green: 240.0 / 255.0, blue: 232.0 / 255.0, alpha: 1)
