import LigneCore
import SwiftUI

/// Écran 2 de la maquette : les itinéraires proposés.
struct JourneyListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var reminder: String?
    @State private var detail: Journey?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.bottom, 14)

            ScrollView {
                VStack(spacing: 12) {
                    planB
                    SortPicker(selection: $model.sort)
                    content
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .refreshable { await model.searchJourneys() }
        }
        .background(Theme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .bottom) {
            if let journey = model.selectedJourney, model.journeyLoad == .loaded {
                VStack(spacing: 8) {
                    if let reminder {
                        Text(reminder)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.live)
                            .transition(.opacity)
                    }
                    HStack(spacing: 10) {
                        Button {
                            Task {
                                let message = await model.scheduleLeaveReminder(for: journey)
                                guard model.selectedJourney?.id == journey.id else { return }
                                withAnimation { reminder = message }
                            }
                        } label: {
                            Image(systemName: reminder == nil ? "bell" : "bell.badge")
                                .font(.system(size: 18, weight: .semibold))
                                .symbolEffect(.bounce, value: reminder)
                                .contentTransition(.symbolEffect(.replace))
                                .foregroundStyle(Theme.text)
                                .frame(width: 56, height: 56)
                                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                        .accessibilityLabel("Me prévenir quand partir")
                        Button {
                            model.startGuidance(journey)
                        } label: {
                            Label("Démarrer le guidage", systemImage: "location.north")
                        }
                        .buttonStyle(PrimaryButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 8)
                .background(Theme.background.overlay(alignment: .top) { Rectangle().fill(Theme.surfaceRaised).frame(height: 1) })
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: model.journeyLoad)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: model.sort)
        .onChange(of: model.sort) { _, _ in
            // Le bouton de guidage doit suivre le nouveau premier choix, même si l'ancien reste dans la liste.
            model.selectedJourneyID = model.sortedJourneys.first?.id
        }
        .onChange(of: model.selectedJourneyID) { _, _ in reminder = nil }
        .sheet(item: $detail) { journey in
            JourneyDetailView(journey: journey)
                .statistiques("detail_trajet")
                .presentationDragIndicator(.visible)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 44, height: 44)
                    .background(Theme.surface, in: Circle())
            }
            .accessibilityLabel("Retour")
            VStack(alignment: .leading, spacing: 2) {
                Text("\(LigneFormat.shortName(model.resolvedOrigin?.name ?? String(localized: "Départ"))) → \(LigneFormat.shortName(model.destination?.name ?? ""))")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(Theme.muted)
            }
            Spacer()
            if model.isDemo { DemoBadge() }
        }
    }

    /// Plan B : une ligne des itinéraires proposés est interrompue ou perturbée ? On propose de l'éviter ; les lignes
    /// déjà évitées se remettent d'un toucher.
    @ViewBuilder
    private var planB: some View {
        if model.journeyLoad == .loaded, let status = model.disruptedLinesInResults.first {
            HStack(alignment: .top, spacing: 12) {
                LineBadge(line: status.line, size: 28)
                VStack(alignment: .leading, spacing: 6) {
                    Text(status.level == .blocked
                         ? String(localized: "\(status.line.displayName) interrompu")
                         : String(localized: "\(status.line.displayName) perturbé"))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.text)
                    if let message = status.messages.first {
                        Text(message)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.warningText)
                            .lineLimit(3)
                    }
                    Button {
                        Task { await model.avoid(status.line) }
                    } label: {
                        Label("Plan B : éviter \(status.line.displayName)", systemImage: "arrow.triangle.branch")
                    }
                    .buttonStyle(ChipButtonStyle())
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Theme.warningBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .transition(.opacity)
        }
        if !model.avoidedLines.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Text("Plan B, sans :")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                    ForEach(model.avoidedLines, id: \.self) { line in
                        Button {
                            Task { await model.stopAvoiding(line) }
                        } label: {
                            HStack(spacing: 6) {
                                if line.code.isEmpty {
                                    Text(line.modeName)
                                } else {
                                    LineBadge(line: line, size: 20)
                                }
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .bold))
                            }
                        }
                        .buttonStyle(ChipButtonStyle())
                        .accessibilityLabel("Ne plus éviter \(line.code.isEmpty ? line.modeName : line.displayName)")
                    }
                }
            }
        }
    }

    /// Ce qui n'a pas marché, et quoi faire maintenant : chaque échec a sa solution, en un geste.
    @ViewBuilder
    private func failure(_ message: String) -> some View {
        switch model.journeyError {
        case .network?:
            EmptyState(mood: .sleeping, title: Text("Pas de réseau"),
                       message: Text("La recherche repart toute seule dès que le réseau revient.")) {
                retryButton
            }
        case .noSolution?:
            EmptyState(mood: .lost, title: Text("Aucun itinéraire à cette heure-ci"),
                       message: Text(noSolutionHint)) {
                if model.wheelchair {
                    Button("Autoriser les escaliers") { model.wheelchair = false; retry() }
                        .buttonStyle(ChipButtonStyle())
                }
                if !model.avoidedLines.isEmpty {
                    Button("Ne plus éviter de ligne") { model.avoidedLines = []; retry() }
                        .buttonStyle(ChipButtonStyle())
                }
                if model.date != nil {
                    Button("Partir maintenant") { model.date = nil; model.timeMode = .departure; retry() }
                        .buttonStyle(ChipButtonStyle())
                } else {
                    Button("Partir dans 30 min") { model.date = Date().addingTimeInterval(1800); retry() }
                        .buttonStyle(ChipButtonStyle())
                }
            }
        case .quota?, .server?, .decoding?, .unauthorized?:
            EmptyState(mood: .sad, title: Text("Le service ne répond pas"), message: Text(message)) {
                retryButton
            }
        default:
            EmptyState(mood: .calm, title: Text(message)) {
                retryButton
            }
        }
    }

    /// Les réglages qui peuvent expliquer l'absence d'itinéraire.
    private var noSolutionHint: String {
        if model.wheelchair { return String(localized: "Sans escaliers, il n'y a pas de chemin possible. Essayez avec, ou à une autre heure.") }
        if !model.avoidedLines.isEmpty { return String(localized: "En évitant cette ligne, il n'y a pas de chemin possible. Essayez sans, ou à une autre heure.") }
        return String(localized: "Le service est peut-être fini pour aujourd'hui. Essayez une autre heure, ou un arrêt proche.")
    }

    private var retryButton: some View {
        Button("Réessayer", action: retry)
            .buttonStyle(ChipButtonStyle())
    }

    private func retry() {
        Haptic.tap.play()
        Task { await model.searchJourneys() }
    }

    private var subtitle: String {
        guard let date = model.date else { return String(localized: "Départ maintenant · \(LigneFormat.time(Date()))") }
        return model.timeMode == .departure
            ? String(localized: "Départ à \(LigneFormat.time(date))")
            : String(localized: "Arrivée à \(LigneFormat.time(date))")
    }

    @ViewBuilder
    private var content: some View {
        switch model.journeyLoad {
        case .idle, .loading:
            ForEach(0..<3, id: \.self) { index in SkeletonCard().staggeredAppear(index, step: 0.08) }
        case .failed(let message):
            failure(message)
                .padding(.vertical, 16)
                .haptic(.error, trigger: model.journeyError) { _, error in error != nil }
        case .loaded:
            ForEach(Array(model.sortedJourneys.enumerated()), id: \.element.id) { index, journey in
                JourneyCard(
                    journey: journey,
                    badge: index == 0 ? badge : nil,
                    isSelected: journey.id == model.selectedJourney?.id,
                    onShowDetail: { detail = journey }
                )
                .onTapGesture {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.selectedJourneyID = journey.id }
                }
                .accessibilityAddTraits(.isButton)
                .staggeredAppear(index, step: 0.07)
                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
            }
            moreButton
        }
    }

    /// Plus de solutions : les départs suivants (les arrivées d'avant, en mode « Arriver à »), ajoutés à la liste.
    private var moreButton: some View {
        Button {
            Task { await model.searchMore() }
        } label: {
            HStack(spacing: 8) {
                if model.isLoadingMore {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: model.timeMode == .arrival ? "arrow.up.circle" : "arrow.down.circle")
                        .font(.system(size: 15, weight: .semibold))
                }
                Text(model.timeMode == .arrival ? "Plus de trajets, plus tôt" : "Plus de trajets, plus tard")
                    .font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(model.isLoadingMore)
        .padding(.top, 4)
        .accessibilityHint("Ajoute d'autres itinéraires à la liste")
    }

    private var badge: String {
        switch model.sort {
        case .fastest: return String(localized: "Recommandé")
        case .lessWalking: return String(localized: "Le moins de marche")
        case .fewerTransfers: return String(localized: "Le plus simple")
        }
    }
}

struct SortPicker: View {
    @Binding var selection: JourneySort
    @Namespace private var namespace
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            ForEach(JourneySort.allCases) { sort in
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { selection = sort }
                } label: {
                    Text(LocalizedStringKey(sort.rawValue))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(selection == sort ? Theme.text : Theme.muted)
                        .multilineTextAlignment(.center)
                        .lineLimit(textSize.isAccessibilitySize ? nil : 2)
                        .allowsTightening(true)
                        .minimumScaleFactor(0.8)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 3)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                        .background {
                            if selection == sort {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Theme.track)
                                    .matchedGeometryEffect(id: "sort", in: namespace)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == sort ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct JourneyCard: View {
    let journey: Journey
    let badge: String?
    let isSelected: Bool
    var onShowDetail: (() -> Void)? = nil

    /// Ponctualité mesurée à cette heure : « Souvent en retard » si une ligne l'est, « Fiable » si toutes le sont.
    @ViewBuilder
    private var reliabilityNote: some View {
        let known = journey.transitLegs.compactMap(\.reliability)
        if let worst = known.max(by: { $0.delay < $1.delay }), worst.isOftenLate {
            Label("Souvent en retard à cette heure · \(max(1, Int((Double(worst.delay) / 60).rounded()))) min en moyenne",
                  systemImage: "clock.badge.exclamationmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.warning)
        } else if !known.isEmpty, known.count == journey.transitLegs.count, known.allSatisfy(\.isDependable) {
            Label("Fiable à cette heure", systemImage: "checkmark.seal")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.live)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    if let badge {
                        Text(badge).eyebrowStyle(Theme.live)
                    }
                    Text(LigneFormat.duration(journey.duration))
                        .font(Theme.display(badge == nil ? 30 : 40))
                        .monospacedDigit()
                        .foregroundStyle(Theme.text)
                        .contentTransition(.numericText())
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text("\(LigneFormat.time(journey.departure)) → \(LigneFormat.time(journey.arrival))")
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(badge == nil ? Theme.muted : Theme.text)
                    Text(LigneFormat.transfers(journey.transfers, hasTransit: !journey.transitLegs.isEmpty))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
            }

            SegmentBar(journey: journey)
            LegChain(journey: journey)
            // Le trajet en clair : quelle ligne, jusqu'où.
            Text(RouteSteps.oneLine(journey))
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            reliabilityNote

            if let first = journey.transitLegs.first, let line = first.line {
                Rectangle().fill(Theme.divider).frame(height: 1)
                HStack(spacing: 8) {
                    if first.observedAt != nil {
                        // Heure corrigée d'après le GPS d'un voyageur à bord de ce véhicule.
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Theme.live)
                            .accessibilityLabel("Position réelle du véhicule")
                    } else if first.isRealtime {
                        LiveDot()
                    }
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        (Text(LigneFormat.countdown(to: first.departure, from: context.date)).bold().foregroundStyle(first.isRealtime ? Theme.live : Theme.text)
                         + Text(" · \(LigneFormat.shortName(first.boardingStop?.name ?? "")), dir. \(line.shortDirection)").foregroundStyle(Theme.textSecondary))
                            .font(.system(size: 13))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let fare = journey.fareCents {
                        Text(LigneFormat.fare(cents: fare))
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .foregroundStyle(Theme.muted)
                    }
                }
            }

            if isSelected, let onShowDetail {
                Button(action: onShowDetail) {
                    HStack(spacing: 6) {
                        Image(systemName: "list.bullet.rectangle")
                        Text("Voir le détail du trajet")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Theme.faint)
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(PressableStyle(scale: 0.98))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(18)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(isSelected ? Theme.text : .clear, lineWidth: 1.5)
        }
        .scaleEffect(isSelected ? 1 : 0.985)
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

/// Carte grise animée pendant le chargement.
struct SkeletonCard: View {
    @State private var dim = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            RoundedRectangle(cornerRadius: 6).frame(width: 110, height: 30)
            Capsule().frame(height: 8)
            RoundedRectangle(cornerRadius: 6).frame(width: 180, height: 22)
        }
        .foregroundStyle(Theme.track)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .opacity(dim ? 0.5 : 1)
        .onAppear {
            guard !Effects.shared.reduced else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true }
        }
        .accessibilityLabel("Chargement des itinéraires")
    }
}
