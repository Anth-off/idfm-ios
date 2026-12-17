import SwiftUI

enum PassColor: String, CaseIterable {
    case blue, mint, violet, amber
    static let key = "pass.color"

    var name: LocalizedStringKey {
        switch self {
        case .blue: return "Bleu électrique"
        case .mint: return "Menthe"
        case .violet: return "Violet"
        case .amber: return "Ambre"
        }
    }

    var accent: Color {
        switch self {
        case .blue: return Color(hex: "5794FF")
        case .mint: return Color(hex: "41E5BA")
        case .violet: return Color(hex: "BC98FF")
        case .amber: return Color(hex: "FFBD50")
        }
    }

    var ink: Color {
        switch self {
        case .blue: return Color(hex: "074AE6")
        case .mint: return Color(hex: "026452")
        case .violet: return Color(hex: "6823CC")
        case .amber: return Color(hex: "9B4600")
        }
    }
}

/// Ticket avec talon perforé. Le tracé stylisé est décoratif et n'encode aucune donnée.
struct PassTicket: View {
    let color: PassColor
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: AppInfo.name.uppercased())
                    .font(.caption2.weight(.bold)).tracking(1.7)
                Text(verbatim: "Pass Réseau")
                    .font(.largeTitle.weight(.black).width(.condensed))
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                route.frame(height: 20).padding(.top, 5)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 19)
            if !typeSize.isAccessibilitySize {
                Color.clear.frame(width: 68, height: 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white)
        .background {
            ZStack {
                LinearGradient(colors: [color.ink, Color(hex: "092059")], startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [color.accent.opacity(0.55), .clear], center: .bottomLeading,
                               startRadius: 0, endRadius: 170)
                if !typeSize.isAccessibilitySize {
                    Canvas { context, size in
                        var tear = Path()
                        tear.move(to: CGPoint(x: size.width - 68, y: 0))
                        tear.addLine(to: CGPoint(x: size.width - 68, y: size.height))
                        context.stroke(tear, with: .color(.white.opacity(0.65)),
                                       style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        let trail: [CGFloat] = [1, 3, 1, 1, 4, 2, 1, 2, 3, 1]
                        var y: CGFloat = 17
                        var i = 0
                        while y < size.height - 18 {
                            let h = trail[i % trail.count]
                            context.fill(Path(CGRect(x: size.width - 52, y: y, width: 36, height: h)),
                                         with: .color(.white.opacity(0.86)))
                            y += h + 2
                            i += 1
                        }
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .mask {
            Canvas { context, size in
                var ticket = Path(CGRect(origin: .zero, size: size))
                if !typeSize.isAccessibilitySize {
                    for y in [CGFloat.zero, size.height] {
                        ticket.addEllipse(in: CGRect(x: size.width - 76, y: y - 8, width: 16, height: 16))
                    }
                }
                context.fill(ticket, with: .color(.white), style: FillStyle(eoFill: true))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var route: some View {
        Canvas { context, size in
            let w = size.width
            let stations = [CGPoint(x: 6, y: 14), CGPoint(x: w * 0.30, y: 14),
                            CGPoint(x: w * 0.65, y: 6), CGPoint(x: w - 7, y: 6)]
            var line = Path()
            line.move(to: stations[0])
            line.addLine(to: CGPoint(x: w * 0.39, y: 14))
            line.addLine(to: CGPoint(x: w * 0.39 + 10, y: 6))
            line.addLine(to: stations[3])
            context.stroke(line, with: .color(.white.opacity(0.85)), lineWidth: 3)
            for (index, point) in stations.enumerated() {
                let r: CGFloat = index == 3 ? 5 : 3.5
                let disc = Path(ellipseIn: CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2))
                context.fill(disc, with: .color(index == 3 ? .white : color.ink))
                context.stroke(disc, with: .color(.white), lineWidth: 2)
            }
        }.accessibilityHidden(true)
    }
}

struct PassEntry: View {
    @Environment(AppModel.self) private var model
    @State private var presented = false
    @AppStorage(PassColor.key) private var color = PassColor.blue

    var body: some View {
        let active = model.networkPass.unlocked
        Button {
            model.networkPass.page = .report
            presented = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "ticket.fill")
                    .rotationEffect(.degrees(-18))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(active ? color.ink : PassColor.blue.ink, in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Pass Réseau").font(.body.bold()).foregroundStyle(Theme.text)
                    Text(active ? String(localized: "Mes bilans et mes couleurs") : String(localized: "Comparer mes trajets et personnaliser l’app"))
                        .font(.footnote).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Theme.muted)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("networkpass.open")
        .fullScreenCover(isPresented: $presented) { PassView() }
    }
}
