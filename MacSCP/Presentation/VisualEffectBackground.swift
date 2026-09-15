import AppKit
import SwiftUI

/// A real `NSVisualEffectView`, because the Finder sidebar's look is not a colour.
///
/// It is vibrancy: the wall behind the window blurred and tinted, reacting as the
/// window moves and dimming when it loses focus. A flat fill can be matched to it
/// under one wallpaper and will be wrong under every other one — which is why the
/// sidebar never quite read as native no matter which grey was chosen.
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        // Matches the system: sidebars go flat and grey when their window is not the
        // active one, which is how you tell at a glance where the keyboard is going.
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}
