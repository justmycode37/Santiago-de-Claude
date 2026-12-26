import SwiftUI

/// A round button over the map, as the web app has it (index.html `.fab`): on a surface of its own with a soft shadow, filled in the accent
/// where it is on.
struct Fab: View {
    static let size: CGFloat = 44
    let icon: WebIcon
    let label: LocalizedStringKey
    var isOn = false
    let action: () -> Void

    init(_ icon: WebIcon, label: LocalizedStringKey, isOn: Bool = false, action: @escaping () -> Void) {
        (self.icon, self.label, self.isOn, self.action) = (icon, label, isOn, action)
    }

    var body: some View {
        Button(action: action) { Icon(icon) }
            .buttonStyle(FabStyle(isOn: isOn))
            .accessibilityLabel(label)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A `Fab` round anything: the menu's button, whose dots turn into a cross.
struct FabStyle: PrimitiveButtonStyle {
    var isOn = false
    /// nil where what comes of the tap is felt
    var haptic: Haptic? = .select

    func makeBody(configuration: Configuration) -> some View { configuration.felt(haptic).buttonStyle(Look(isOn: isOn)) }

    private struct Look: ButtonStyle {
        let isOn: Bool

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(isOn ? Color.white : Palette.fabInk)
                .frame(width: Fab.size, height: Fab.size)
                .contentShape(Circle())
                .fabSurface(isOn ? Palette.accentGround : configuration.isPressed ? Palette.fabPressed : Palette.fab, in: Circle())
                .overlay { if isOn, configuration.isPressed { Circle().fill(.black.opacity(0.18)) } }
                .animation(.easeInOut(duration: 0.3), value: isOn)
        }
    }
}

extension View {
    /// What stands over the map lies on this, with the web's shadow (`--bar-bg`, `--shadow`).
    func fabSurface(_ color: Color = Palette.fab, in shape: some Shape) -> some View { background { FabSurface(color: color, shape: shape) } }
}

private struct FabSurface<S: Shape>: View {
    let color: Color, shape: S
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // (a CSS blur is twice the radius of a system shadow)
        shape.fill(color)
            .shadow(color: .black.opacity(scheme == .dark ? 0.3 : 0.08), radius: 1.5, y: 1)
            .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.14), radius: 12, y: 6)
    }
}
