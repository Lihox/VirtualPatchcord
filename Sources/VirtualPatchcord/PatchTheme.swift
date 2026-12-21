import AppKit
import CoreText
import SwiftUI

enum PatchTheme {
    static let orange = Color(red: 1, green: 0.478, blue: 0.102)
    static let magenta = Color(red: 0.878, green: 0.094, blue: 0.608)
    static let gradient = LinearGradient(colors: [orange, magenta], startPoint: .leading, endPoint: .trailing)

    static func text(_ size: CGFloat) -> Font { .custom("Onest", size: size) }
    static func display(_ size: CGFloat) -> Font { .custom("Unbounded", size: size).weight(.medium) }

    static func registerFonts() {
        for name in ["Onest", "Unbounded"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

private struct PatchCard: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}

extension View {
    func patchCard() -> some View { modifier(PatchCard()) }
    func patchWindowBackground() -> some View { background(PatchWindowBackground()) }
}

private struct PatchWindowBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let strength = scheme == .dark ? 0.14 : 0.2
        ZStack {
            PatchMaterial()
            RadialGradient(colors: [PatchTheme.orange.opacity(strength), .clear], center: .topLeading, startRadius: 0, endRadius: 260)
            RadialGradient(colors: [PatchTheme.magenta.opacity(strength), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 280)
        }.allowsHitTesting(false)
    }
}

private struct PatchMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct PatchPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(PatchTheme.text(13).weight(.semibold))
            .padding(.horizontal, 16).padding(.vertical, 8)
            .foregroundStyle(Color(white: 0.04))
            .background(Capsule().fill(PatchTheme.gradient))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

struct PatchTitleBar: View {
    let title: String
    var body: some View {
        Text(title).font(PatchTheme.display(12)).foregroundStyle(Color(white: 0.04))
            .frame(maxWidth: .infinity).frame(height: 32).background(PatchTheme.gradient)
            .overlay(PatchWindowDragHandle().accessibilityHidden(true))
    }
}

private struct PatchWindowDragHandle: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
}

struct PatchStatus: View {
    let title: String
    let systemImage: String
    var body: some View {
        Label(title, systemImage: systemImage).font(PatchTheme.text(11))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
    }
}
