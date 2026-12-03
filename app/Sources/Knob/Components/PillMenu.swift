import SwiftUI

/// Knob's one dropdown, dressed as a recessed hardware pill: a DropdownCard on the Mac, a native `Menu` on iPhone.
/// Use it for every choice list (presets, outputs). Never build another dropdown.
struct PillMenu<Item: Hashable>: View {
    let items: [Item]
    let selection: Item?
    let title: (Item) -> String
    let placeholder: String
    /// An SF Symbol beside each choice in the open menu.
    var icon: ((Item) -> String)? = nil
    let onSelect: (Item) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var open = false

    var body: some View {
        #if os(macOS)
        // A native menu in the menu bar panel greyed the pill and drew nothing on a click (no
        // menu window at all), as the ••• menu once did, so on the Mac it opens a DropdownCard.
        Button { open.toggle() } label: { label }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .popover(isPresented: $open, arrowEdge: .bottom) {
                DropdownCard(width: 210) {
                    ViewThatFits(in: .vertical) {
                        rows
                        ScrollView { rows }.frame(height: 360)
                    }
                }
                .environment(\.colorScheme, scheme)
            }
            .background(RecessedPill())
            .overlay(alignment: .leading) { chevron }
        #else
        nativeMenu
        #endif
    }

    #if os(macOS)
    private var rows: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(items, id: \.self) { item in
                DropdownRow(title: title(item), trailing: item == selection ? "✓" : nil, action: {
                    open = false
                    onSelect(item)
                }) {
                    if let icon { Image(systemName: icon(item)).font(.system(size: 12)) }
                }
            }
        }
    }
    #endif

    /// A single piece of text that fills the whole pill, so a click anywhere on it opens the
    /// choices. (A label built from several views, an icon plus text, made SwiftUI split a menu
    /// into separate buttons, and clicking the name opened an empty menu.)
    private var label: some View {
        Text(selection.map(title) ?? placeholder)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Palette.of(scheme).label)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.leading, 24)
            .padding(.trailing, 10)
            .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24, alignment: .leading)
            .contentShape(Rectangle())
    }

    /// Drawn over the pill and never takes clicks.
    private var chevron: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(Palette.of(scheme).label)
            .padding(.leading, 10)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var nativeMenu: some View {
        Menu {
            ForEach(items, id: \.self) { item in
                if let icon {
                    // A toggle, so the chosen one keeps its tick beside its own icon.
                    Toggle(isOn: Binding(get: { item == selection }, set: { _ in onSelect(item) })) {
                        Label(title(item), systemImage: icon(item))
                    }
                } else {
                    Button { onSelect(item) } label: {
                        if item == selection { Label(title(item), systemImage: "checkmark") } else { Text(title(item)) }
                    }
                }
            }
        } label: { label }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .background(RecessedPill())
        .overlay(alignment: .leading) { chevron }
    }
}

/// The recessed rounded-rectangle used behind pills and small hardware buttons.
struct RecessedPill: View {
    var cornerRadius: CGFloat = 7
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette.of(scheme)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(p.pillFill)
            .overlay(shape.stroke(p.pillStroke, lineWidth: 1))
            .overlay(shape.stroke(LinearGradient(colors: [Color.black.opacity(scheme == .dark ? 0.35 : 0.08), .clear],
                                                 startPoint: .top, endPoint: .center), lineWidth: 1))
    }
}

/// A small square hardware button with an SF Symbol, matching the pills.
struct HardwareIconButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Palette.of(scheme).label)
                .frame(width: 24, height: 24)
                .background(RecessedPill())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
