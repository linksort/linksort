import SwiftUI

/// Chakra button variants used by the web app.
public enum LSButtonVariant {
    /// Default Chakra "solid gray": `gray.100` bg, `gray.800` text.
    case solid
    /// `colorScheme="brand"`: `brand.500` bg, white text.
    case brand
    /// Transparent, `gray.100` on press.
    case ghost
    /// Outline: 1pt `gray.200` border.
    case outline
    /// `colorScheme="red"` / `red.800` destructive.
    case red
    /// Solid brand-tinted (used for selected view-picker buttons).
    case brandSubtle
    /// A gray control chip in its "on" state (`bg="gray.200"`): the chat and
    /// Notebook toggles.
    case solidActive
    /// `variant="outline" colorScheme="brand"`: 1pt brand border, brand text.
    case outlineBrand
}

public enum LSButtonSize {
    case md, sm, xs

    public var height: CGFloat {
        switch self {
        case .md: return Theme.Layout.buttonHeight
        case .sm: return Theme.Layout.buttonHeightSm
        case .xs: return Theme.Layout.buttonHeightXs
        }
    }

    public var font: Font {
        switch self {
        case .md: return .inter(Theme.Fonts.base, weight: .semibold)
        case .sm: return .inter(Theme.Fonts.sm, weight: .semibold, relativeTo: .subheadline)
        case .xs: return .inter(Theme.Fonts.xs, weight: .semibold, relativeTo: .caption)
        }
    }

    public var horizontalPadding: CGFloat {
        switch self {
        case .md: return 16
        case .sm: return 12
        case .xs: return 8
        }
    }

    public var iconSize: CGFloat {
        switch self {
        case .md: return 16
        case .sm: return 14
        case .xs: return 12
        }
    }
}

public struct LSButtonStyle: ButtonStyle {
    public var variant: LSButtonVariant = .solid
    public var size: LSButtonSize = .md
    /// Square icon button (no horizontal padding; width == height).
    public var isIcon = false
    public var fullWidth = false
    public var cornerRadius: CGFloat = Theme.Radius.lg
    /// Lets a long label take more lines at large text sizes.
    public var wraps = false

    public init(variant: LSButtonVariant = .solid, size: LSButtonSize = .md, isIcon: Bool = false, fullWidth: Bool = false, cornerRadius: CGFloat = Theme.Radius.lg, wraps: Bool = false) {
        self.variant = variant
        self.size = size
        self.isIcon = isIcon
        self.fullWidth = fullWidth
        self.cornerRadius = cornerRadius
        self.wraps = wraps
    }

    @Environment(\.isEnabled) private var isEnabled

    public func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(size.font)
            .foregroundStyle(foreground)
            .padding(.vertical, wraps ? 4 : 0)
            .frame(minHeight: size.height, maxHeight: wraps ? nil : size.height)
            .frame(minWidth: isIcon ? size.height : nil, maxWidth: fullWidth ? .infinity : nil)
            .padding(.horizontal, isIcon ? 0 : size.horizontalPadding)
            .background(background(pressed: pressed))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: hasBorder ? 1 : 0)
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .opacity(isEnabled ? 1 : 0.4)
            // A plain rectangle, not the rounded one that is drawn: with a
            // rounded content shape a touch near one button's edge goes to
            // the next button in the row (a touch has a radius, and the later
            // sibling within it wins), so on iPad even a tap on the middle of
            // a 2rem icon button lands on its neighbor.
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.15), value: pressed)
    }

    private var foreground: Color {
        switch variant {
        case .brand, .red: return .white
        case .brandSubtle: return .white
        case .outlineBrand: return Theme.Colors.brand500
        default: return Theme.Colors.gray800
        }
    }

    private var borderColor: Color {
        switch variant {
        case .outline: return Theme.Colors.gray200
        case .outlineBrand: return Theme.Colors.brand500
        default: return .clear
        }
    }

    private var hasBorder: Bool { variant == .outline || variant == .outlineBrand }

    private func background(pressed: Bool) -> Color {
        switch variant {
        case .solid: return pressed ? Theme.Colors.gray300 : Theme.Colors.gray100
        case .solidActive: return pressed ? Theme.Colors.gray300 : Theme.Colors.gray200
        case .brand: return pressed ? Theme.Colors.brand600 : Theme.Colors.brand500
        case .brandSubtle: return pressed ? Theme.Colors.brand600 : Theme.Colors.brand500
        case .ghost: return pressed ? Theme.Colors.gray200 : .clear
        case .outline: return pressed ? Theme.Colors.gray100 : .clear
        case .outlineBrand: return pressed ? Theme.Colors.brand25 : .clear
        case .red: return pressed ? Color(hex: 0xA3233A) : Theme.Colors.red800
        }
    }
}

public extension ButtonStyle where Self == LSButtonStyle {
    static func ls(_ variant: LSButtonVariant = .solid, size: LSButtonSize = .md, icon: Bool = false, fullWidth: Bool = false, radius: CGFloat = Theme.Radius.lg, wraps: Bool = false) -> LSButtonStyle {
        LSButtonStyle(variant: variant, size: size, isIcon: icon, fullWidth: fullWidth, cornerRadius: radius, wraps: wraps)
    }
}

/// A square icon button with an accessibility label (web tooltip/aria label).
public struct LSIconButton: View {
    public let systemImage: String?
    public var custom: String? = nil
    public var customViewBox: CGRect = CGRect(x: 0, y: 0, width: 24, height: 24)
    public let label: String
    public var variant: LSButtonVariant = .solid
    public var size: LSButtonSize = .md
    public var radius: CGFloat = Theme.Radius.lg
    public var isLoading = false
    public let action: () -> Void

    public init(systemImage: String, label: String, variant: LSButtonVariant = .solid, size: LSButtonSize = .md, radius: CGFloat = Theme.Radius.lg, isLoading: Bool = false, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.label = label
        self.variant = variant
        self.size = size
        self.radius = radius
        self.isLoading = isLoading
        self.action = action
    }

    public init(custom: String, viewBox: CGRect = CGRect(x: 0, y: 0, width: 24, height: 24), label: String, variant: LSButtonVariant = .solid, size: LSButtonSize = .md, radius: CGFloat = Theme.Radius.lg, isLoading: Bool = false, action: @escaping () -> Void) {
        self.systemImage = nil
        self.custom = custom
        self.customViewBox = viewBox
        self.label = label
        self.variant = variant
        self.size = size
        self.radius = radius
        self.isLoading = isLoading
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            ZStack {
                if isLoading {
                    ProgressView().controlSize(.small)
                } else if let custom {
                    CustomIconView(d: custom, viewBox: customViewBox, size: size.iconSize)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: size.iconSize, weight: .semibold))
                }
            }
        }
        .buttonStyle(.ls(variant, size: size, icon: true, radius: radius))
        .accessibilityLabel(label)
        .disabled(isLoading)
    }
}

/// A label with an optional leading icon, for use inside `LSButtonStyle` buttons.
public struct LSLabel: View {
    public let title: String
    public var systemImage: String? = nil
    public var custom: String? = nil
    public var iconSize: CGFloat = 14
    public var trailing = false

    public init(title: String, systemImage: String? = nil, custom: String? = nil, iconSize: CGFloat = 14, trailing: Bool = false) {
        self.title = title
        self.systemImage = systemImage
        self.custom = custom
        self.iconSize = iconSize
        self.trailing = trailing
    }

    public var body: some View {
        HStack(spacing: 8) {
            if !trailing { icon }
            Text(title).lineLimit(1)
            if trailing { icon }
        }
    }

    @ViewBuilder private var icon: some View {
        if let custom {
            CustomIconView(d: custom, size: iconSize)
        } else if let systemImage {
            Image(systemName: systemImage).font(.system(size: iconSize, weight: .semibold))
        }
    }
}

/// A Chakra-style text `Tag` chip (`gray.100` bg, radius md).
public struct TagChip: View {
    public let text: String
    public var size: LSButtonSize = .sm
    public var onRemove: (() -> Void)? = nil
    /// Corner radius (`md` for personal tags, `lg` for the auto-tag chips on the
    /// link page).
    public var cornerRadius: CGFloat = Theme.Radius.md
    public var semibold = false

    public init(text: String, size: LSButtonSize = .sm, cornerRadius: CGFloat = Theme.Radius.md, semibold: Bool = false, onRemove: (() -> Void)? = nil) {
        self.text = text
        self.size = size
        self.cornerRadius = cornerRadius
        self.semibold = semibold
        self.onRemove = onRemove
    }

    public var body: some View {
        HStack(spacing: 4) {
            Text(text)
                .font(size == .xs ? .lsXsMedium : (semibold ? .lsSmSemibold : .lsSmMedium))
                .lineLimit(1)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove tag \(text)")
            }
        }
        .foregroundStyle(Theme.Colors.gray800)
        .padding(.leading, 10)
        .padding(.trailing, onRemove == nil ? 10 : 4)
        .frame(height: size == .xs ? 24 : 32)
        .background(Theme.Colors.gray100)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Simple left-to-right wrapping layout (Chakra `Wrap`).
public struct FlowLayout: Layout {
    public var spacing: CGFloat = 8
    public var lineSpacing: CGFloat = 8

    public init(spacing: CGFloat = 8, lineSpacing: CGFloat = 8) {
        self.spacing = spacing
        self.lineSpacing = lineSpacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var maxX: CGFloat = 0
        for sub in subviews {
            // Propose the full width so over-long children (e.g. choice
            // buttons) wrap their text instead of overflowing the line.
            let size = sub.sizeThatFits(ProposedViewSize(width: maxWidth == .infinity ? nil : maxWidth, height: nil))
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        return CGSize(width: maxWidth == .infinity ? maxX : maxWidth, height: y + lineHeight)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

/// Chakra `Skeleton` placeholder.
public struct SkeletonView: View {
    public var cornerRadius: CGFloat = Theme.Radius.md
    @State private var phase: CGFloat = 0

    public init(cornerRadius: CGFloat = Theme.Radius.md) {
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Theme.Colors.gray100)
            .overlay(
                LinearGradient(colors: [.clear, Color.white.opacity(0.6), .clear], startPoint: .leading, endPoint: .trailing)
                    .offset(x: phase)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            )
            .onAppear {
                withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { phase = 400 }
            }
            .accessibilityHidden(true)
    }
}

/// A thin horizontal rule (`StackDivider` / borders).
public struct LSDivider: View {
    public var color: Color = Theme.Colors.gray200
    public init(color: Color = Theme.Colors.gray200) { self.color = color }
    public var body: some View {
        Rectangle().fill(color).frame(height: 1)
    }
}

public extension View {
    /// Applies the Chakra focus ring (`0 0 0 3 #80a9ff`).
    func lsFocusRing(_ focused: Bool, radius: CGFloat = Theme.Radius.md) -> some View {
        overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(Theme.Colors.focusRing, lineWidth: focused ? 3 : 0)
                .padding(-1)
        )
    }

    /// Card shadow (`shadow.sm`).
    func lsShadowSm() -> some View {
        shadow(color: Theme.Shadow.smColor, radius: Theme.Shadow.smRadius, x: 0, y: Theme.Shadow.smY)
    }

    /// The floating glow for popovers, menus and pills.
    func lsShadowFloat() -> some View {
        shadow(color: Theme.Shadow.floatColor, radius: Theme.Shadow.floatRadius, x: 0, y: Theme.Shadow.floatY)
    }
}

/// Lucide "highlighter": the glyph for notes and highlights on cards and the
/// Notebook toggle (`HighlighterIcon` in `CustomIcons.jsx`). A 2px stroke like
/// Chakra's `EditIcon` so it sits next to SF Symbols at the same weight.
public struct HighlighterIcon: View {
    public var size: CGFloat = 14
    public var lineWidth: CGFloat = 2

    public init(size: CGFloat = 14, lineWidth: CGFloat = 2) {
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        // The stroke is applied after `SVGShape` scales the 24-unit viewBox to
        // `size`, so a 2-unit stroke becomes `2 * size / 24` points.
        let style = StrokeStyle(lineWidth: lineWidth * size / 24, lineCap: .round, lineJoin: .round)
        ZStack {
            SVGShape(d: "M9 11L3 17v3h9l3-3").stroke(style: style)
            SVGShape(d: "M22 12l-4.6 4.6a2 2 0 0 1-2.8 0l-5.2-5.2a2 2 0 0 1 0-2.8L14 4").stroke(style: style)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
