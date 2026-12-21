import SwiftUI

// The settings as cards: a small title, a card with one row for each choice, and a
// quiet line below. Panes stay plain `Form`s; these styles draw them.

/// Where a settings form shows the note of a section.
enum SectionNotes: Sendable {
    /// A quiet line under the card.
    case below
    /// Behind a small "?" beside the title of the section. For a page with a note under each
    /// card, where the lines together are more than the page needs to say at a glance.
    case behindHelp
}

extension EnvironmentValues {
    @Entry var sectionNotes: SectionNotes = .below
}

struct CardFormStyle: FormStyle {
    func makeBody(configuration: Configuration) -> some View { CardForm(configuration: configuration) }
}

private struct CardForm: View {
    let configuration: FormStyleConfiguration
    @Environment(\.sectionNotes) private var notes

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Group(sections: configuration.content) { sections in
              ForEach(Array(sections.enumerated()), id: \.element.id) { number, section in
                // A note needs a title to stand beside.
                let behindHelp = notes == .behindHelp && !section.header.isEmpty && !section.footer.isEmpty
                VStack(alignment: .leading, spacing: 8) {
                    if !section.header.isEmpty {
                        HStack(spacing: 3) {
                            section.header.font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.textTertiary)
                                .accessibilityAddTraits(.isHeader)
                            if behindHelp { SectionHelp { section.footer }.place("help:\(number)") }
                        }
                        .padding(.horizontal, 4)
                    }
                    Card(padding: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(subviews: section.content) { row in
                                row.padding(.horizontal, 16).padding(.vertical, 10)
                                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                                if row.id != section.content.last?.id {
                                    Rectangle().fill(Palette.hairline).frame(height: 1).padding(.leading, 16)
                                }
                            }
                        }
                    }
                    if !section.footer.isEmpty, !behindHelp {
                        section.footer.font(.system(size: 12)).foregroundStyle(Palette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
                    }
                }
              }
            }
        }
        .font(.system(size: 13.5))
        .foregroundStyle(Palette.text)
    }
}

/// A small "?" beside the title of a section. A click shows the note of the section,
/// above the mark, so that the card which the note explains stays in view.
struct SectionHelp<Note: View>: View {
    @ViewBuilder let note: Note
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: "questionmark.circle").font(.system(size: 12, weight: .medium))
                .foregroundStyle(open || hovering ? Palette.text : Palette.textTertiary)
                .frame(width: 20, height: 16).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("About this section")
        .popover(isPresented: $open, arrowEdge: .top) {
            note.font(.system(size: 12.5)).foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 264, alignment: .leading).padding(14)
        }
    }
}

/// The first text is the name of the row. The others explain it.
struct RowLabel<Label: View>: View {
    let label: Label

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Group(subviews: label) { parts in
                ForEach(parts) { part in
                    if part.id == parts.first?.id {
                        part.font(.system(size: 13.5, weight: .medium)).foregroundStyle(Palette.text)
                    } else {
                        part.font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The name at the left, the control at the right.
struct CardRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 16) {
            RowLabel(label: configuration.label)
            Spacer(minLength: 8)
            configuration.content
        }
    }
}

/// A switch at the right end of its row. The whole row is the target.
struct CardToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 16) {
            RowLabel(label: configuration.label)
            Spacer(minLength: 8)
            Switch(isOn: configuration.isOn).place("switch")
        }
        .contentShape(Rectangle())
        .onTapGesture { configuration.isOn.toggle() }
        .accessibilityElement(children: .combine)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }

    struct Switch: View {
        let isOn: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        /// What fills the track. A switch that cannot change is never coral: it keeps its
        /// place, on or off, and shows it in grey.
        enum Track: Equatable { case on, onDisabled, off }

        static func track(isOn: Bool, enabled: Bool) -> Track { !isOn ? .off : enabled ? .on : .onDisabled }

        private var fill: Color {
            switch Self.track(isOn: isOn, enabled: enabled) {
            case .on: return Palette.coral
            case .onDisabled: return Palette.textTertiary
            case .off: return Palette.raised
            }
        }

        var body: some View {
            Capsule().fill(fill).frame(width: 38, height: 22)
                .overlay(Capsule().strokeBorder(isOn ? .clear : Palette.stroke))
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 18, height: 18).shadow(color: .black.opacity(0.25), radius: 1, y: 1).padding(2)
                }
                .opacity(enabled ? 1 : 0.5)
                .animation(reduceMotion ? nil : BrandTokens.easeOut, value: isOn)
        }
    }
}

/// The same switch in a line of text, with its name after it.
struct InlineToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            CardToggleStyle.Switch(isOn: configuration.isOn)
            configuration.label
        }
        .contentShape(Rectangle())
        .onTapGesture { configuration.isOn.toggle() }
        .accessibilityElement(children: .combine)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}

/// A choice from a menu, with its name at the left.
struct ChoiceRow<Value: Hashable, Content: View>: View {
    let title: String
    var detail: String?
    @Binding var selection: Value
    @ViewBuilder let content: Content

    init(_ title: String, detail: String? = nil, selection: Binding<Value>, @ViewBuilder content: () -> Content) {
        self.title = title
        self.detail = detail
        _selection = selection
        self.content = content()
    }

    var body: some View {
        LabeledContent {
            ChoiceMenu(title, selection: $selection) { content }
        } label: {
            Text(title)
            if let detail { Text(detail) }
        }
    }
}

/// Where named parts of a view are: "menu:" and the title for a choice menu, "help:" and the
/// number of the section for its "?". Nothing reads it in the app: a test reads it to click a
/// control, or to compare two places.
struct Places: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    /// Names the place of this view, for a test. A place inside a named view does not come through:
    /// name the inner part alone. (The transform form of this preference crashed in SwiftUI.)
    func place(_ name: String) -> some View { anchorPreference(key: Places.self, value: .bounds) { [name: $0] } }
}

/// A pop-up menu that SwiftUI draws. The system pop-up button costs 7 to 20 ms each,
/// and a settings page has up to four of them.
struct ChoiceMenu<Value: Hashable, Content: View>: View {
    let title: String
    @Binding var selection: Value
    @ViewBuilder let content: Content
    @State private var hovering = false

    init(_ title: String, selection: Binding<Value>, @ViewBuilder content: () -> Content) {
        self.title = title
        _selection = selection
        self.content = content()
    }

    var body: some View {
        Menu {
            // The items are the system's. A settings form sets its own switch for every toggle,
            // and a choice of a menu is a toggle too: with that style each choice became two
            // items, its name and an empty one, and the menu was twice as high.
            Picker(title, selection: $selection) { content }.pickerStyle(.inline).labelsHidden()
                .toggleStyle(.automatic).labeledContentStyle(.automatic)
        } label: {
            HStack(spacing: 8) {
                current.lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Palette.textTertiary)
            }
            .font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.text)
            .padding(.leading, 12).padding(.trailing, 9).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Palette.raised : Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.stroke))
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .onHover { hovering = $0 }
        .accessibilityHint(title)
        .place("menu:" + title)
    }

    /// The words of the choice that is set.
    private var current: some View {
        Group(subviews: content) { choices in
            ForEach(choices) { choice in
                if choice.containerValues.tag(for: Value.self) == selection { choice }
            }
        }
    }
}

extension View {
    /// Draws a settings form in the look of the window.
    func settingsCards() -> some View {
        formStyle(CardFormStyle()).labeledContentStyle(CardRowStyle()).toggleStyle(CardToggleStyle()).buttonStyle(QuietButton())
    }
}

/// "Allowed" in green, anything else in coral, with words as well as color.
struct StateLabel: View {
    let text: String
    let good: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: good ? "checkmark.circle.fill" : "circle.dotted").font(.system(size: 12))
                .foregroundStyle(good ? Palette.others : Palette.coralText)
            Text(text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.textSecondary)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}
