import SwiftUI

/// The app's colour identity, in one place.
///
/// Dark-only by design — the window forces `.dark`, because these values were
/// chosen against a dark surface and a light-mode flip would produce a palette
/// nobody validated.
enum Theme {
    // Surfaces, darkest to lightest. Close to neutral on purpose: the earlier values
    // carried a blue cast that reads as a themed editor rather than a tool, and it
    // fought the warm accent every time the two sat side by side.
    static let base          = Color(hex: 0x0A0B0D)
    static let surface       = Color(hex: 0x0E0F12)
    static let surfaceRaised = Color(hex: 0x16181C)
    static let surfaceHigh   = Color(hex: 0x1D2025)

    static let border     = Color(hex: 0x24272D)
    static let borderSoft = Color(hex: 0x1A1D21)

    // Softened from near-white. On a dark surface, maximum contrast glares and makes
    // long lists tiring; stepping back one notch keeps them readable and calmer.
    static let textPrimary   = Color(hex: 0xDCDFE4)
    static let textSecondary = Color(hex: 0x9096A0)
    static let textMuted     = Color(hex: 0x5F646D)

    /// Upload and download, as a validated categorical pair — re-checked against the
    /// neutral surface above: ΔE 19.9 under protanopia, 24.3 in normal vision, both
    /// clearing 3:1 contrast. Direction is *also* carried by an arrow glyph
    /// everywhere it is used, so the colour is never the only cue.
    ///
    /// A more muted pair was tried and failed the chroma floor — desaturated far
    /// enough to look restrained, the cyan reads as grey.
    static let upload   = Color(hex: 0xC98500)
    static let download = Color(hex: 0x2E9DBF)

    /// Brand accent — deliberately the same hue as upload, since sending files is
    /// what the app is for.
    static let accent       = upload
    static let accentBright = Color(hex: 0xE8A317)

    /// Reserved for state, never reused as a series colour, and always paired with
    /// a glyph or a word.
    static let good = Color(hex: 0x199E70)
    static let bad  = Color(hex: 0xD9534F)

    static func tint(for direction: TransferDirection) -> Color {
        direction == .upload ? upload : download
    }
}

/// The type scale, in one place.
///
/// Centralised because "make everything a bit bigger" should be a handful of edits
/// here rather than thirty scattered `size:` literals that drift apart the moment
/// two of them get missed.
/// The macOS system metrics, used deliberately rather than invented.
///
/// 13 pt is `NSFont.systemFontSize` — what Finder, Mail and every stock list view
/// use for their primary text. 11 pt is `NSFont.smallSystemFontSize`, which is what
/// those same windows use for secondary detail and sidebar section titles. Picking
/// our own numbers made the app look adjacent to the system rather than part of it,
/// which is most of what "unprofessional" means on this platform.
///
/// Nothing goes above `.medium`: heavy weights bloom on a dark surface and a list of
/// them reads as shouting.
enum Typography {
    /// File and server names — the text people actually read.
    static let row = Font.system(size: 13)
    static let rowStrong = Font.system(size: 13, weight: .medium)

    /// Sizes, permissions, speeds. Monospaced so columns line up and digits don't
    /// jitter while they count.
    static let numeric = Font.system(size: 11, design: .monospaced)

    /// Buttons, toggles, chips.
    static let control = Font.system(size: 13)
    static let controlStrong = Font.system(size: 13, weight: .medium)

    /// Bar headings.
    static let heading = Font.system(size: 13, weight: .medium)

    /// Sidebar section titles and status pills.
    static let label = Font.system(size: 11, weight: .medium)
}

/// The one button look in the app: bordered, quiet at rest, and awake under the
/// pointer.
///
/// A shared style rather than per-call-site modifiers, because hover state needs
/// `@State` and every place that reimplemented it would drift — and because a
/// control that doesn't react to the pointer reads as decoration rather than
/// something you can press.
struct ChromeButtonStyle: ButtonStyle {
    var tint: Color = Theme.textSecondary
    var cornerRadius: CGFloat = 7

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, tint: tint, cornerRadius: cornerRadius)
    }

    private struct Chrome: View {
        let configuration: ButtonStyleConfiguration
        let tint: Color
        let cornerRadius: CGFloat

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(foreground)
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(isActive ? Theme.surfaceHigh : Theme.surfaceRaised.opacity(0.55))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .strokeBorder(border, lineWidth: 1)
                )
                // Pressed reads before hover: if you are pressing it, you already know
                // the pointer is there.
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.13), value: isHovering)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
                .onHover { hovering in
                    // A disabled control must stay visibly dead, or the feedback is a
                    // lie about what a click would do.
                    isHovering = hovering && isEnabled
                }
        }

        private var isActive: Bool { isEnabled && isHovering }

        private var foreground: Color {
            guard isEnabled else { return Theme.textMuted.opacity(0.4) }
            return isHovering ? Theme.accentBright : tint
        }

        private var border: Color {
            guard isEnabled else { return Theme.border.opacity(0.5) }
            return isHovering ? Theme.accent.opacity(0.55) : Theme.border
        }
    }
}

/// The one filled button in the app.
///
/// Reserved for a screen with a single obvious action and nothing competing with
/// it — if two of these ever appear together, one of them is not the primary action.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Primary(configuration: configuration)
    }

    private struct Primary: View {
        let configuration: ButtonStyleConfiguration

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(foreground)
                .background(RoundedRectangle(cornerRadius: 9).fill(fill))
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .animation(.easeOut(duration: 0.13), value: isHovering)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
                .onHover { isHovering = $0 && isEnabled }
        }

        /// Near-black on amber. Dark ink is what makes a filled warm button legible —
        /// white text on this hue lands well under the contrast floor.
        private var foreground: Color {
            isEnabled ? Color(hex: 0x120E06) : Theme.textMuted
        }

        private var fill: Color {
            guard isEnabled else { return Theme.surfaceHigh }
            return isHovering ? Theme.accentBright : Theme.accent
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red:   Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8)  & 0xFF) / 255,
            blue:  Double( hex        & 0xFF) / 255,
            opacity: 1
        )
    }
}
