import SwiftUI

extension EnvironmentValues {
    @Entry var componentGlass = false
}

extension View {
    func componentSurface(_ radius: CGFloat, fill: Color, tint: Color? = nil, border: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return modifier(ComponentSurface(shape: shape, fill: fill, tint: tint, border: border))
    }

    func componentCapsule(fill: some ShapeStyle) -> some View {
        modifier(ComponentSurface(shape: Capsule(), fill: fill, tint: nil, border: false))
    }

    // A partial-height sheet already provides its own system glass surface.
    func componentSheet(detents: Set<PresentationDetent> = [.medium, .large]) -> some View {
        environment(\.componentGlass, false)
            .presentationDetents(detents)
    }

    func componentButton(prominent: Bool = false) -> some View {
        modifier(ComponentButton(prominent: prominent))
    }
}

private struct ComponentSurface<Surface: InsettableShape, Fill: ShapeStyle>: ViewModifier {
    @Environment(\.componentGlass) private var enabled
    let shape: Surface
    let fill: Fill
    let tint: Color?
    let border: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26, *), enabled {
            content.environment(\.componentGlass, false)
                .glassEffect(.regular.tint(tint), in: shape)
        } else {
            content.background(fill, in: shape).overlay {
                if border { shape.strokeBorder(Color(uiColor: .separator).opacity(0.5)).allowsHitTesting(false) }
            }
        }
    }
}

private struct ComponentButton: ViewModifier {
    @Environment(\.componentGlass) private var enabled
    let prominent: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26, *), enabled {
            if prominent { content.buttonStyle(.glassProminent) }
            else { content.buttonStyle(.glass) }
        } else if prominent {
            content.buttonStyle(.borderedProminent)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

// Let the native list clip rows to its section shape and keep its swipe actions.
private struct GlassRows: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.listRowBackground(ComponentRowBackground())
        } else {
            content
        }
    }
}

@available(iOS 26, *)
private struct ComponentRowBackground: View {
    @Environment(\.componentGlass) private var enabled

    var body: some View {
        if enabled {
            Color.clear.glassEffect(.regular, in: Rectangle())
        } else {
            Color(uiColor: .secondarySystemGroupedBackground)
        }
    }
}

struct CenteredLoadingRow: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        VStack(spacing: 6) {
            ProgressView()
            Text(title).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }
}

struct ComponentList<Content: View>: View {
    var loading: LocalizedStringKey? = nil
    @ViewBuilder let content: Content

    var body: some View {
        List { content.modifier(GlassRows()) }
            .scrollIndicators(.hidden, axes: .vertical)
            .overlay {
                if let loading { ProgressView(loading).allowsHitTesting(false) }
            }
    }
}

struct ComponentForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Form { content.modifier(GlassRows()) }
            .scrollIndicators(.hidden, axes: .vertical)
    }
}
