import AnnotateCore
import AppKit
import SwiftUI

// The pieces that every page of the window shares. They follow onboarding:
// plain type, rounded cards on a quiet ground, and one coral action per view.

enum ButtonSize {
    case small, large
    var height: CGFloat { self == .large ? 40 : 30 }
    var radius: CGFloat { self == .large ? 10 : 8 }
    var font: Font { .system(size: self == .large ? 15 : 12.5, weight: .semibold) }
    var inset: CGFloat { self == .large ? 18 : 12 }
}

/// The one primary action of a view: coral with dark text, as in onboarding.
struct CoralButton: ButtonStyle {
    var size: ButtonSize = .small
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(size.font).lineLimit(1)
            .foregroundStyle(BrandTokens.onCoral)
            .padding(.horizontal, size.inset).frame(height: size.height)
            .background(RoundedRectangle(cornerRadius: size.radius, style: .continuous)
                .fill(configuration.isPressed ? BrandTokens.coralPress : BrandTokens.coral))
            .opacity(enabled ? 1 : 0.4)
            .modifier(Pressed(on: configuration.isPressed))
            .contentShape(Rectangle())
    }
}

/// Every other button with a label.
struct QuietButton: ButtonStyle {
    var size: ButtonSize = .small
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(size.font).lineLimit(1)
            .foregroundStyle(Palette.text)
            .padding(.horizontal, size.inset).frame(height: size.height)
            .background(RoundedRectangle(cornerRadius: size.radius, style: .continuous)
                .fill(configuration.isPressed ? Palette.raised : Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: size.radius, style: .continuous).strokeBorder(Palette.stroke))
            .opacity(enabled ? 1 : 0.4)
            .modifier(Pressed(on: configuration.isPressed))
            .contentShape(Rectangle())
    }
}

/// The press motion of the brand: 0.96 for 80 ms. Reduce Motion turns it off.
struct Pressed: ViewModifier {
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(on && !reduceMotion ? BrandTokens.pressScale : 1)
            .animation(.easeOut(duration: BrandTokens.pressDuration), value: on)
    }
}

struct PressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(enabled ? 1 : 0.4).modifier(Pressed(on: configuration.isPressed))
    }
}

/// A rounded card on the ground.
struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline))
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.textTertiary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The title of a page, in its top row. Every page has it there, at one height.
struct PageHeading: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(BrandTokens.title).tracking(-22 * 0.015).foregroundStyle(Palette.text).lineLimit(1)
            .accessibilityAddTraits(.isHeader)
            .place("page title: \(text)")
    }
}

/// The line under the title of a page.
struct PageDetail: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        // A detail can hold a fact that the person agrees to, so it takes more lines before it loses words.
        Text(text).font(.system(size: 13)).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// A title with its detail, for a sheet. A page has `PageHeading` in its top row.
struct PageTitle: View {
    let text: String
    var detail: String?
    init(_ text: String, detail: String? = nil) { self.text = text; self.detail = detail }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text).font(BrandTokens.title).tracking(-22 * 0.015).foregroundStyle(Palette.text)
                .accessibilityAddTraits(.isHeader)
            // A detail can hold a fact that the person agrees to, so it takes more lines before it loses words.
            if let detail {
                Text(detail).font(.system(size: 13)).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct Chip: View {
    let text: String
    let strong: Bool

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: strong ? .semibold : .regular))
            .foregroundStyle(strong ? Palette.text : Palette.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, 9).frame(height: 24)
            .background(Capsule().fill(strong ? Palette.raised : Palette.surface))
            .overlay(Capsule().strokeBorder(Palette.hairline))
    }
}

/// A key or chord, for example ⌘K.
struct KeyHint: View {
    let keys: String
    init(_ keys: String) { self.keys = keys }

    var body: some View {
        Text(keys).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.textTertiary)
            .padding(.horizontal, 5).frame(height: 18)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.raised))
            .accessibilityHidden(true)
    }
}

/// Two or more choices in one track. The picked one is a raised pill that slides.
struct SegmentedSwitch<Value: Hashable>: View {
    let options: [(value: Value, title: String, symbol: String?, count: Int?)]
    @Binding var selection: Value
    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { o in
                let on = o.value == selection
                Button { withAnimation(reduceMotion ? nil : BrandTokens.easeOut) { selection = o.value } } label: {
                    HStack(spacing: 6) {
                        if let symbol = o.symbol { Image(systemName: symbol).font(.system(size: 12, weight: .medium)) }
                        Text(o.title).font(.system(size: 13, weight: on ? .semibold : .medium)).lineLimit(1).fixedSize()
                        if let count = o.count {
                            Text("\(count)").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Palette.textTertiary).fixedSize()
                        }
                    }
                    .foregroundStyle(on ? Palette.text : Palette.textSecondary)
                    .padding(.horizontal, 12).frame(height: 28)
                    .background {
                        if on {
                            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.surface)
                                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.hairline))
                                .shadow(color: .black.opacity(0.08), radius: 1, y: 1)
                                .matchedGeometryEffect(id: "pill", in: space)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.raised))
        .accessibilityElement(children: .contain)
    }
}

/// A borderless icon button. The help text is its name for VoiceOver.
struct IconButton: View {
    let symbol: String
    let help: String
    var active = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? Palette.coralText : Palette.textSecondary)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hover ? Palette.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// A rounded search field with a clear button.
struct SearchField: View {
    @Binding var text: String
    let prompt: String
    var focused: FocusState<Bool>.Binding
    var onSubmit: () -> Void = {}

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.textTertiary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused(focused)
                .onSubmit(onSubmit)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.textTertiary)
                    .help("Clear").accessibilityLabel("Clear the search")
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Palette.text)
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.field))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(focused.wrappedValue ? Palette.coral : Palette.stroke, lineWidth: focused.wrappedValue ? 2 : 1))
    }
}

struct EmptyMessage: View {
    let symbol: String
    let title: String
    var detail: String?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 28, weight: .light)).foregroundStyle(Palette.textTertiary)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text)
            if let detail {
                Text(detail).font(.system(size: 13)).foregroundStyle(Palette.textSecondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 320)
            }
        }
        .padding(24)
        .accessibilityElement(children: .combine)
    }
}

/// The header of a page: 52 pt high, and it drags the window.
struct HeaderRow<Content: View>: View {
    var line = true
    /// In the column of the page, with the title and the rows below it.
    var inColumn = false
    /// The width of that column, with its insets.
    var column: CGFloat = SessionsMetrics.column
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 6) { content }
            .padding(.horizontal, inColumn ? SessionsMetrics.inset : 16)
            .frame(maxWidth: inColumn ? column : .infinity)
            .frame(height: SessionsMetrics.header)
            .frame(maxWidth: .infinity)
            .background(WindowDragArea())
            .overlay(alignment: .bottom) { if line { Rectangle().fill(Palette.hairline).frame(height: 1) } }
    }
}

extension View {
    /// The column that the library, the dictionary and the storage share. A row with a ground
    /// of its own gives its inner padding, so that its text starts at the same edge as a title.
    func pageColumn(innerPadding: CGFloat = 0) -> some View {
        padding(.horizontal, SessionsMetrics.inset - innerPadding)
            .frame(maxWidth: SessionsMetrics.column, alignment: .leading)
            .frame(maxWidth: .infinity)
    }

}

/// Gives a page its narrow form from the width that the page gets, in the same layout pass.
///
/// The page's own width does not work for this. A wide page is never narrower than its
/// content, so it can stay above the limit in a window that is too small for it: then it
/// keeps the wide form and runs out of the window. A state that is set after the layout
/// also comes one update late, and the frame between shows the wrong form.
struct NarrowPage<Content: View>: View {
    @ViewBuilder var content: (_ narrow: Bool) -> Content

    var body: some View {
        GeometryReader { g in
            content(g.size.width < SessionsMetrics.narrowPage)
                .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
        }
    }
}

struct VDivider: View {
    var body: some View { Rectangle().fill(Palette.hairline).frame(width: 1).accessibilityHidden(true) }
}

/// An empty area that moves the window, as a title bar does.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.performZoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

/// Wraps its children into lines, for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, p) in zip(subviews, arrange(bounds.width, subviews).points) {
            view.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let s = view.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += line + spacing; line = 0 }
            points.append(CGPoint(x: x, y: y))
            x += s.width + spacing
            line = max(line, s.height)
            widest = max(widest, x - spacing)
        }
        return (points, CGSize(width: min(widest, width), height: y + line))
    }
}

/// Puts text on the clipboard.
@MainActor
func copyToClipboard(_ text: String) {
    let pb = Clipboard.board
    pb.clearContents()
    pb.setString(text, forType: .string)
}

extension View {
    /// A panel over the page. The shadow belongs to the panel's shape, not to what is in it.
    func floating(radius: CGFloat, line: Color = Palette.stroke, shadow: Double = 0.3, blur: CGFloat = 30) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return clipShape(shape)
            .background { shape.fill(Palette.surface).shadow(color: .black.opacity(shadow), radius: blur, y: blur * 0.4) }
            .overlay(shape.strokeBorder(line).allowsHitTesting(false))
    }
}

/// Where "Copy" writes. A test run gets a pasteboard of its own, never the one of the person.
@MainActor
enum Clipboard {
    static let board: NSPasteboard = NSClassFromString("XCTestCase") == nil ? .general : .withUniqueName()
}
