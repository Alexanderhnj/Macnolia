import SwiftUI

// Liquid Glass and the scroll edge effect exist from macOS 26. Everything that uses them goes
// through this file, so older systems get a material that reads the same way.

/// Whether the macOS 26 look is used. `--legacy-look` switches it off on a new system, to see
/// and test what older systems get.
public enum SystemLook {
    public static let legacyForced = CommandLine.arguments.contains("--legacy-look")
}

public enum ScrollEdgeLook: Sendable {
    case soft, hard
}

public extension View {
    /// Liquid Glass in `shape` on macOS 26 and later; a tinted material with a hairline before that.
    @ViewBuilder
    func glass<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *), !SystemLook.legacyForced {
            glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            background {
                ZStack {
                    shape.fill(.regularMaterial)
                    if let tint { shape.fill(tint) }
                    shape.stroke(Color.primary.opacity(0.12), lineWidth: 1)
                }
                .compositingGroup()
                .shadow(color: .black.opacity(0.10), radius: 6, y: 2)
            }
            .contentShape(shape)
        }
    }

    /// Lets glass shapes morph into each other on macOS 26. Older systems cross-fade.
    @ViewBuilder
    func glassID(_ id: some Hashable & Sendable, in namespace: Namespace.ID) -> some View {
        if #available(macOS 26.0, *), !SystemLook.legacyForced {
            glassEffectID(id, in: namespace)
        } else {
            self
        }
    }

    /// The blur or line where scrolling content meets a bar, on macOS 26. Nothing before that.
    @ViewBuilder
    func scrollEdge(_ look: ScrollEdgeLook, for edges: Edge.Set) -> some View {
        if #available(macOS 26.0, *), !SystemLook.legacyForced {
            scrollEdgeEffectStyle(look == .soft ? .soft : .hard, for: edges)
        } else {
            self
        }
    }
}

/// Groups glass shapes so they blend and morph together on macOS 26. A plain group before that.
public struct GlassGroup<Content: View>: View {
    private let spacing: CGFloat?
    private let content: Content

    public init(spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        if #available(macOS 26.0, *), !SystemLook.legacyForced {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

public extension View {
    /// A bar pinned to an edge that scrolling content runs under. On macOS 26 the content blurs
    /// into it; before that it is a plain safe area inset.
    @ViewBuilder
    func edgeBar<Bar: View>(edge: VerticalEdge, alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil,
                            @ViewBuilder content: () -> Bar) -> some View {
        if #available(macOS 26.0, *), !SystemLook.legacyForced {
            safeAreaBar(edge: edge, alignment: alignment, spacing: spacing, content: content)
        } else {
            safeAreaInset(edge: edge, alignment: alignment, spacing: spacing, content: content)
        }
    }
}

public extension View {
    /// A toolbar whose items carry their own look. macOS 26 would draw a shared glass capsule behind
    /// them; this takes it away. Older systems draw none. The check sits here, on the view, because
    /// an availability check inside a toolbar builder does not link in Release builds.
    @ViewBuilder
    func plainToolbar<Items: ToolbarContent>(trailingSpace: Bool = false,
                                             @ToolbarContentBuilder _ items: () -> Items) -> some View {
        let items = items()
        if #available(macOS 26.0, *), !SystemLook.legacyForced {
            if trailingSpace {
                toolbar {
                    items.sharedBackgroundVisibility(.hidden)
                    ToolbarSpacer(.flexible)
                }
            } else {
                toolbar { items.sharedBackgroundVisibility(.hidden) }
            }
        } else {
            toolbar { items }
        }
    }
}
