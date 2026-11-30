import DBLCore
import SwiftUI

/// Léger enfoncement à l'appui.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Gros bouton plein, pleine largeur.
struct BigButtonStyle: ButtonStyle {
    var tint: Color
    var foreground: Color = Palette.ink

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(tint, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct SectionTitle: View {
    let title: String
    var trailing: String?

    init(_ title: String, trailing: String? = nil) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack {
            Text(title).eyebrow()
            Spacer()
            if let trailing {
                Text(trailing).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
            }
        }
    }
}

/// Une valeur clé : libellé, chiffre, couleur.
struct KPITile: View {
    let title: String
    let value: String
    var tint: Color = Theme.text
    var symbol: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(tint)
                }
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Text(value)
                .font(Theme.display(24))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Grille de valeurs clés, 3 par ligne.
struct KPIGrid<Content: View>: View {
    var columns = 3
    @ViewBuilder var content: Content

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
            content
        }
    }
}

/// Retour à la ligne automatique (boutons de consommables).
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += lineHeight + lineSpacing
                x = bounds.minX
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

/// Bouton secondaire d'une carte machine (remplissage, palette, bourrage, action perso).
struct ActionChip: View {
    let symbol: String
    let title: String
    let tint: Color
    var count = 0
    let retroTitle: String
    let action: () -> Void
    let retro: (Date) -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 12, weight: .heavy))
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(tint.opacity(0.22), in: Capsule())
                        .foregroundStyle(tint)
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, 13)
            .frame(minHeight: 46)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tint.opacity(0.25)))
        }
        .buttonStyle(PressableStyle())
        .contextMenu {
            RetroMenuItems(title: retroTitle, apply: retro)
        }
        .accessibilityLabel(Text(retroTitle))
    }
}

/// Entrées « Noter en retard » des menus d'appui long.
struct RetroMenuItems: View {
    @Environment(AppModel.self) private var model
    let title: String
    let apply: (Date) -> Void

    var body: some View {
        Section("Noter en retard") {
            ForEach([2, 5, 10, 15, 30], id: \.self) { minutes in
                Button("Il y a \(minutes) min") {
                    apply(Date().addingTimeInterval(-Double(minutes) * 60))
                }
            }
            Button("Autre heure…") {
                model.retroRequest = RetroRequest(title: title, apply: apply)
            }
        }
    }
}

/// Choix d'une heure précise pour une action notée en retard.
struct RetroTimeSheet: View {
    let request: RetroRequest
    @State private var date = Date()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                DatePicker("Heure", selection: $date, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .environment(\.locale, Locale(identifier: "fr_FR"))
                Button {
                    request.apply(date)
                    dismiss()
                } label: {
                    Text("Noter à \(Fmt.clock(date, calendar: Calendar.current))")
                }
                .buttonStyle(BigButtonStyle(tint: Palette.running))
            }
            .padding(20)
            .navigationTitle(request.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// Bandeau de confirmation en bas de l'écran.
struct ToastHost: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            if let toast = model.toast {
                ToastView(toast: toast)
                    .id(toast.id)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: toast.id) {
                        try? await Task.sleep(for: .seconds(4))
                        if model.toast?.id == toast.id {
                            withAnimation(.snappy) { model.toast = nil }
                        }
                    }
            }
        }
        .animation(.snappy, value: model.toast)
        .padding(.horizontal, 12)
        .padding(.bottom, 70)
    }
}

struct ToastView: View {
    @Environment(AppModel.self) private var model
    let toast: Toast

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: toast.symbol)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Palette.ink)
                .frame(width: 34, height: 34)
                .background(toast.tint, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(toast.title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                if let detail = toast.detail {
                    Text(detail)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            if let undo = toast.undo, !undo.isEmpty {
                Button("Annuler") { model.undo(undo) }
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(toast.tint)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 40)
                    .background(toast.tint.opacity(0.15), in: Capsule())
            }
        }
        .padding(12)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.stroke))
        .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
        .onTapGesture { model.toast = nil }
    }
}
