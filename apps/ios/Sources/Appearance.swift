import SwiftUI

enum MeshAppearance: String, CaseIterable {
    static let key = "appearance"
    case system, light, dark

    var style: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Clearing a SwiftUI color scheme can leave a presented sheet in the previous
/// mode. Apply the preference to this window so open sheets inherit it too.
struct AppearanceWindow: UIViewRepresentable {
    let appearance: MeshAppearance

    final class Anchor: UIView {
        var style: UIUserInterfaceStyle = .unspecified { didSet { apply() } }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        private func apply() {
            guard let window, window.overrideUserInterfaceStyle != style else { return }
            window.overrideUserInterfaceStyle = style
        }
    }

    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ anchor: Anchor, context: Context) { anchor.style = appearance.style }
}

struct AppearancePicker: View {
    @Binding var selection: MeshAppearance
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        if type.isAccessibilitySize {
            ForEach(MeshAppearance.allCases, id: \.self) { choice in
                option(choice, row: true)
            }
        } else {
            HStack(spacing: 8) {
                ForEach(MeshAppearance.allCases, id: \.self) { choice in
                    option(choice, row: false)
                }
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))
        }
    }

    private func option(_ choice: MeshAppearance, row: Bool) -> some View {
        let selected = selection == choice
        let title = choice.rawValue.capitalized
        return Button {
            selection = choice
        } label: {
            let layout = row ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 8))
            layout {
                sample(choice)
                Text(title).font(row ? .body : .subheadline).fontWeight(selected ? .semibold : .regular)
                    .fixedSize(horizontal: false, vertical: true)
                if row { Spacer(minLength: 0) }
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(selected ? Color.accentColor : Color(.secondaryLabel))
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.vertical, row ? 2 : 10)
            .background(Color.accentColor.opacity(selected && !row ? 0.10 : 0), in: .rect(cornerRadius: 16))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(choice == .system ? "Follows your device appearance." : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // Use Mesh's actual dynamic accent in both halves of the System preview.
    private func sample(_ choice: MeshAppearance) -> some View {
        func chat(_ scheme: ColorScheme) -> some View {
            VStack(spacing: 5) {
                Capsule().fill(Color(.systemGray5)).frame(width: 28, height: 8).frame(maxWidth: .infinity, alignment: .leading)
                Capsule().fill(Color("AccentColor")).frame(width: 34, height: 8).frame(maxWidth: .infinity, alignment: .trailing)
                Capsule().fill(Color(.systemGray5)).frame(width: 18, height: 8).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8).frame(width: 62, height: 50)
            .background(Color(.systemBackground))
            .environment(\.colorScheme, scheme)
        }
        return chat(choice == .dark ? .dark : .light)
            .overlay {
                if choice == .system { chat(.dark).mask(alignment: .trailing) { Rectangle().frame(width: 31) } }
            }
            .clipShape(.rect(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(Color(.separator), lineWidth: 0.5) }
            .accessibilityHidden(true)
    }
}
