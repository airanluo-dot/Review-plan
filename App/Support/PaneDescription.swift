import AppKit
import SwiftUI

/// SwiftUI supplies native, sometimes nested, split-pane containers. Name only
/// anonymous structural groups without changing their role, children or focus.
struct PaneDescription: NSViewRepresentable {
    let label: String

    func makeNSView(context: Context) -> Marker { Marker(frame: .zero) }
    func updateNSView(_ view: Marker, context: Context) { view.label = label }

    final class Marker: NSView {
        var label = "" { didSet { schedule() } }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            schedule()
        }
        private func schedule() {
            guard window != nil, !label.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }
        private func apply() {
            var candidate = superview
            while let view = candidate {
                if view is NSSplitView { break }
                if view.accessibilityRole() == .group, (view.accessibilityLabel() ?? "").isEmpty {
                    view.setAccessibilityLabel(label)
                }
                candidate = view.superview
            }
        }
    }
}
