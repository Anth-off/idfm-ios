import LigneCore
import StoreKit
import SwiftUI

struct PassView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(PassColor.key) private var color = PassColor.blue
    @State private var choice = NetworkPlan.annual
    @State private var managing = false
    #if OUTILS || DEBUG
    @State private var testingSubscriptions = false
    #endif

    private var store: PassStore { model.networkPass }
    private var offer: PassStore.Offer? { store.offers.first { $0.id == choice } ?? store.offers.first }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 16) {
                    PassTicket(color: store.unlocked ? color : .blue)
                        .padding(.top, 12).id("ticket")
                    if store.unlocked {
                        member
                    } else {
                        comparison
                        options
                        if model.account.baseURL != nil { PassAccessView() }
                        PassIconPicker()
                    }
                    if let message = store.message {
                        Text(message)
                            .foregroundStyle(Theme.warningText).font(.callout)
                            .multilineTextAlignment(.center).accessibilityIdentifier("networkpass.notice")
                    }
                    links
                }
                .frame(maxWidth: 520).padding(.horizontal, 18)
                .padding(.bottom, 24).frame(maxWidth: .infinity)
            }
            .onChange(of: store.unlocked) { _, unlocked in
                if !unlocked { store.page = .report }
                reader.scrollTo("ticket", anchor: .top)
            }
        }
        .background {
            LinearGradient(colors: [Color(hex: "0B2053"), Color(hex: "091328"), Theme.background],
                           startPoint: .top, endPoint: .bottom).ignoresSafeArea()
        }
        .safeAreaInset(edge: .top, spacing: 0) { topBar }
        .foregroundStyle(.white)
        .tint(store.unlocked ? color.accent : PassColor.blue.accent)
        .manageSubscriptionsSheet(isPresented: $managing)
        .onChange(of: managing) { _, open in
            if !open { Task { await store.refresh() } }
        }
        .task(id: "\(phase == .active)-\(store.unlocked)") {
            guard phase == .active else { return }
            if !store.checked { await store.refresh() }
            if !store.unlocked && store.offers.isEmpty { await store.loadOffers() }
        }
        .task { await store.access.refresh() }
        .onDisappear { store.message = nil }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.body.bold()).frame(width: 44, height: 44)
                    .background(.white.opacity(0.10), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fermer").accessibilityIdentifier("networkpass.close")
            Spacer()
            #if OUTILS || DEBUG
            if store.activePlan == nil && (!store.access.hasGift || store.preview) {
                if store.preview {
                    Button("Quitter l’aperçu") { store.preview = false }
                        .accessibilityIdentifier("pass.preview.end")
                } else {
                    Button("Aperçu sans achat") {
                        store.message = nil
                        store.preview = true
                    }
                    .disabled(store.busy)
                    .accessibilityIdentifier("pass.preview.start")
                }
            }
            #endif
            if store.activePlan != nil {
                Button("Gérer l’abonnement") { managing = true }
            }
        }
        .buttonStyle(.plain)
        .font(.subheadline.weight(.semibold))
        .frame(minHeight: 44)
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 5)
        .background(Color(hex: "0B2053"))
    }

    @ViewBuilder private var member: some View {
        if let account = store.access.current, store.access.hasGift {
            HStack(spacing: 5) {
                Image(systemName: account.owner ? "person.badge.key.fill" : "gift.fill")
                if account.owner {
                    Text("Propriétaire · Pass à vie")
                } else if let end = account.end {
                    Text("Pass offert jusqu’au \(end.formatted(date: .abbreviated, time: .shortened))")
                } else {
                    Text("Pass offert à vie")
                }
            }
            .font(.subheadline.bold()).foregroundStyle(Theme.live)
            .accessibilityIdentifier("networkpass.gift")
        } else if let plan = store.activePlan {
            Label(plan == .annual ? String(localized: "Abonnement annuel actif") :
                    String(localized: "Abonnement mensuel actif"), systemImage: "checkmark.seal.fill")
                .font(.subheadline.bold()).foregroundStyle(Theme.live)
                .accessibilityIdentifier("networkpass.active")
        } else {
            #if OUTILS || DEBUG
            Text("Aperçu TestFlight · Aucun achat")
                .font(.footnote.weight(.semibold)).foregroundStyle(Theme.warningText)
            #endif
        }
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        layout {
            tab(.report, "Bilan", icon: "chart.bar.fill")
            tab(.style, "Style", icon: "paintpalette.fill")
            tab(.access, "Accès", icon: store.access.isOwner ? "gift.fill" : "person.fill")
        }
        .padding(4).background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        switch store.page {
        case .report: PassReportView()
        case .style: PassStyleView()
        case .access:
            #if OUTILS || DEBUG
            if !store.preview && (store.access.hasGift || store.activePlan != nil) {
                subscriptionTest
            }
            #endif
            PassAccessView()
            if store.activePlan != nil {
                Button("Gérer l’abonnement") { managing = true }.frame(minHeight: 44)
            } else if store.access.hasGift {
                Text("Un Pass offert ne modifie pas un abonnement Apple existant.")
                    .font(.footnote).foregroundStyle(Theme.textSecondary)
                Button("Restaurer les achats") { Task { await store.restore() } }.disabled(store.busy)
            }
        }
    }

    #if OUTILS || DEBUG
    // Le Pass offert masque normalement les achats. Dans la bêta, StoreKit permet de tester les deux
    // formules sans déconnecter le propriétaire ni modifier les droits accordés par le serveur.
    private var subscriptionTest: some View {
        VStack(spacing: 8) {
            if store.access.hasGift, let plan = store.activePlan {
                Text(plan == .annual ? String(localized: "Abonnement annuel actif") :
                        String(localized: "Abonnement mensuel actif"))
                    .font(.subheadline.bold()).foregroundStyle(Theme.live)
            }
            Button {
                choice = store.activePlan == .annual ? .monthly : .annual
                store.message = nil
                testingSubscriptions = true
            } label: {
                Label("Tester les abonnements", systemImage: "testtube.2")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent).tint(PassColor.blue.ink)
            .disabled(store.busy || !store.checked)
            .accessibilityIdentifier("diagnostics.pass.offers")
            Text("TestFlight · Achats simulés, sans débit.")
                .font(.footnote).foregroundStyle(Theme.textSecondary)
        }
        .sheet(isPresented: $testingSubscriptions, onDismiss: { store.message = nil }) {
            NavigationStack {
                ScrollView {
                    VStack(spacing: 16) {
                        PassTicket(color: .blue)
                        Text("TestFlight · Achats simulés, sans débit.")
                            .font(.subheadline.bold()).foregroundStyle(Theme.live)
                        if let plan = store.activePlan {
                            Text(plan == .annual ? String(localized: "Abonnement annuel actif") :
                                    String(localized: "Abonnement mensuel actif"))
                                .font(.subheadline).accessibilityIdentifier("diagnostics.pass.active")
                        }
                        options
                        if let message = store.message {
                            Text(message).font(.callout).foregroundStyle(Theme.warningText)
                        }
                        links
                    }
                    .multilineTextAlignment(.center).padding(18)
                    .frame(maxWidth: 520).frame(maxWidth: .infinity)
                }
                .background(Theme.background).foregroundStyle(.white)
                .navigationTitle("Tester les abonnements")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Fermer") { testingSubscriptions = false }
                    }
                }
            }
            .preferredColorScheme(.dark)
            .task { await store.loadOffers() }
        }
    }
    #endif

    private func tab(_ item: PassStore.Page, _ label: LocalizedStringKey, icon: String) -> some View {
        Button { store.page = item } label: {
            VStack(spacing: 4) {
                Image(systemName: icon)
                Text(label)
            }
            .font(.footnote.bold()).padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(store.page == item ? color.ink : .clear, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(store.page == item ? .isSelected : [])
        .accessibilityIdentifier("networkpass.page." + item.rawValue)
    }

    private var comparison: some View {
        VStack(spacing: 0) {
            if !typeSize.isAccessibilitySize {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Text("Gratuit").frame(minWidth: 76)
                    Text(verbatim: "Pass").frame(width: 62)
                        .padding(.vertical, 9)
                        .background(PassColor.blue.ink, in: UnevenRoundedRectangle(topLeadingRadius: 13, topTrailingRadius: 13))
                }.font(.subheadline.bold())
            }
            benefit("Guidage et temps réel", free: true)
            benefit("Historique et statistiques", free: true)
            benefit("Bilans détaillés", free: false)
            benefit("Comparaison de deux périodes", free: false)
            benefit("Couleur des onglets et du Pass", free: false)
            benefit("30 icônes au choix", free: false)
            benefit("Français fun", free: false)
        }
        .padding(.bottom, 2)
    }

    private func benefit(_ title: LocalizedStringKey, free: Bool) -> some View {
        let detail = free ? String(localized: "Gratuit et Pass") : String(localized: "Pass uniquement")
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                if typeSize.isAccessibilitySize {
                    Text(detail).font(.caption).foregroundStyle(PassColor.blue.accent)
                }
            }
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10)
            if !typeSize.isAccessibilitySize {
                Image(systemName: free ? "checkmark" : "minus")
                    .foregroundStyle(free ? .white : Theme.faint).frame(width: 76)
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color(hex: "83BEFF")).frame(width: 62)
                    .frame(maxHeight: .infinity).background(Theme.position.opacity(0.23))
            }
        }
        .font(.body.bold())
        .overlay(alignment: .bottom) { Divider().overlay(.white.opacity(0.12)) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(detail))
    }

    @ViewBuilder private var options: some View {
        if !store.checked || (!store.access.checked && !store.access.unavailable) || store.loading && store.offers.isEmpty {
            ProgressView().frame(minHeight: 60)
        } else if let selected = offer {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                ForEach(store.offers) { item in
                    planButton(item, selected: item.id == selected.id)
                }
            }
            VStack(spacing: 10) {
                Button {
                    Task {
                        #if OUTILS || DEBUG
                        if testingSubscriptions {
                            await store.testPurchase(selected)
                            return
                        }
                        #endif
                        await store.purchase(selected)
                    }
                } label: {
                    Group {
                        if store.busy {
                            ProgressView().tint(.white)
                        } else {
                            Text(selected.weekTrial ? String(localized: "Essayer gratuitement 7 jours") : String(localized: "S’abonner"))
                                .font(.headline).multilineTextAlignment(.center)
                        }
                    }.frame(maxWidth: .infinity, minHeight: 28)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.roundedRectangle(radius: 17))
                .tint(PassColor.blue.ink).frame(maxWidth: .infinity)
                .disabled(store.busy || store.loading || !store.access.checked || !canPurchase || store.activePlan == selected.id)
                .accessibilityIdentifier("networkpass.purchase")
                Text(renewal(selected))
                    .font(.footnote).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
            }
        } else {
            VStack(spacing: 6) {
                Text("Les offres de l’App Store sont indisponibles pour le moment.")
                    .multilineTextAlignment(.center).font(.callout).foregroundStyle(Theme.textSecondary)
                Button("Réessayer") { Task { await store.loadOffers() } }
                    .frame(minHeight: 44).disabled(store.busy)
            }
        }
    }

    private var canPurchase: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-pass-test") { return true }
        #endif
        return model.account.privacyURL != nil
    }

    private func planButton(_ item: PassStore.Offer, selected: Bool) -> some View {
        Button { choice = item.id } label: {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.id == .monthly ? String(localized: "Mensuel") : String(localized: "Annuel"))
                        .font(.subheadline).foregroundStyle(Theme.textSecondary)
                    Text(verbatim: item.product.displayPrice).font(.title3.bold())
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color(hex: "82BCFF") : Theme.muted)
            }
            .padding(13).frame(maxWidth: .infinity)
            .background(selected ? Theme.position.opacity(0.22) : .white.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(selected ? PassColor.blue.accent : .white.opacity(0.16),
                                                                      lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain).disabled(store.busy)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("networkpass." + item.id.rawValue)
    }

    private func renewal(_ selected: PassStore.Offer) -> String {
        let price = selected.product.displayPrice
        let frequency = selected.id == .monthly ? String(localized: "\(price) par mois") : String(localized: "\(price) par an")
        if selected.weekTrial {
            return String(localized: "7 jours gratuits, puis \(frequency). Renouvellement automatique, résiliable dans l’App Store.")
        }
        return String(localized: "\(frequency). Renouvellement automatique, résiliable dans l’App Store.")
    }

    private var links: some View {
        VStack(spacing: 0) {
            if !store.unlocked {
                Button("Restaurer les achats") { Task { await store.restore() } }
                    .disabled(store.busy).frame(minHeight: 44)
                    .accessibilityIdentifier("networkpass.restore")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { legalLinks }.fixedSize()
                VStack { legalLinks }
            }
        }.font(.footnote.weight(.semibold)).tint(Color(hex: "9AC6FF"))
    }

    @ViewBuilder private var legalLinks: some View {
        if let url = model.account.privacyURL {
            Link("Politique de confidentialité", destination: url).frame(minHeight: 44)
        }
        if let url = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/") {
            Link("Conditions d’utilisation", destination: url).frame(minHeight: 44)
        }
    }
}
