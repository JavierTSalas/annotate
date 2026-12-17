import SwiftUI

// The settings as cards: a small title, a card with one row for each choice, and a
// quiet line below. Panes stay plain `Form`s; these styles draw them.

struct CardFormStyle: FormStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            ForEach(sections: configuration.content) { section in
                VStack(alignment: .leading, spacing: 8) {
                    if !section.header.isEmpty {
                        section.header.font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.textTertiary)
                            .padding(.horizontal, 4).accessibilityAddTraits(.isHeader)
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
                    if !section.footer.isEmpty {
                        section.footer.font(.system(size: 12)).foregroundStyle(Palette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
                    }
                }
            }
        }
        .font(.system(size: 13.5))
        .foregroundStyle(Palette.text)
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
            Switch(isOn: configuration.isOn)
        }
        .contentShape(Rectangle())
        .onTapGesture { configuration.isOn.toggle() }
        .accessibilityElement(children: .combine)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }

    private struct Switch: View {
        let isOn: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Capsule().fill(isOn ? Palette.coral : Palette.raised).frame(width: 38, height: 22)
                .overlay(Capsule().strokeBorder(isOn ? .clear : Palette.stroke))
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 18, height: 18).shadow(color: .black.opacity(0.25), radius: 1, y: 1).padding(2)
                }
                .opacity(enabled ? 1 : 0.4)
                .animation(reduceMotion ? nil : BrandTokens.easeOut, value: isOn)
        }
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
            Picker(title, selection: $selection) { content }.labelsHidden().pickerStyle(.menu).fixedSize()
        } label: {
            Text(title)
            if let detail { Text(detail) }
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
