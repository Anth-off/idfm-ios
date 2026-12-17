import Foundation
import LigneCore
import Observation
import StoreKit

/// Apple vérifie les abonnements. Les accès offerts sont liés au compte, indépendamment des achats.
@MainActor
@Observable
final class PassStore {
    enum Page: String { case report, style, access }

    // Changer la teinte de l'app peut recréer la vue présentée. Garder la page jusqu'à la prochaine ouverture.
    var page = Page.report

    struct Offer: Identifiable {
        let id: NetworkPlan
        let product: Product
        let weekTrial: Bool
    }

    private let bundle = Bundle.main.bundleIdentifier ?? ""
    let access = PassAccess()
    var language = AppLanguage.chosen {
        didSet { AppLanguage.chosen = language }
    }

    var funEnabled: Bool { unlocked && L10n.isFunIdentifier(language) }

    func chooseLanguage(_ id: String) {
        guard !L10n.isFunIdentifier(id) || unlocked else { return }
        language = id
    }
    private(set) var offers: [Offer] = []
    private(set) var activePlan: NetworkPlan?
    private(set) var loading = false
    private(set) var busy = false
    private(set) var checked = false
    private(set) var nextCheck: Date?
    var message: String?
    @ObservationIgnored private var revision = 0

    #if OUTILS || DEBUG
    // Ne survit pas à une fermeture de l'app et n'intervient jamais dans la restauration.
    var preview = false
    #endif

    var unlocked: Bool {
        #if OUTILS || DEBUG
        if preview { return true }
        #endif
        return activePlan != nil || access.hasGift
    }

    func observe() async {
        for await update in StoreKit.Transaction.updates {
            if Task.isCancelled { break }
            switch update {
            case .verified(let transaction):
                guard NetworkPlan.match(transaction.productID, bundle: bundle) != nil else { continue }
                await refresh()
                await transaction.finish()
            case .unverified:
                await refresh()
            }
        }
    }

    func refresh() async {
        revision &+= 1
        let current = revision
        var plan: NetworkPlan?
        var expiry: Date?
        // currentEntitlements inclut aussi le délai de grâce accordé par Apple.
        for await entry in StoreKit.Transaction.currentEntitlements {
            guard case .verified(let transaction) = entry, transaction.productType == .autoRenewable,
                  transaction.revocationDate == nil, !transaction.isUpgraded,
                  let known = NetworkPlan.match(transaction.productID, bundle: bundle) else { continue }
            plan = known
            expiry = transaction.expirationDate
        }
        guard !Task.isCancelled, revision == current else { return }
        activePlan = plan
        checked = true
        nextCheck = expiry.map { max($0.addingTimeInterval(1), Date().addingTimeInterval(30)) }
        #if OUTILS || DEBUG
        if plan != nil { preview = false }
        #endif
    }

    func loadOffers() async {
        guard !loading, !busy else { return }
        loading = true
        defer { loading = false }
        do {
            let products = try await Product.products(for: NetworkPlan.allCases.map { $0.productID(bundle: bundle) })
            var result: [Offer] = []
            for plan in NetworkPlan.allCases {
                guard let product = products.first(where: { $0.id == plan.productID(bundle: bundle) }),
                      product.type == .autoRenewable, let subscription = product.subscription,
                      subscription.subscriptionPeriod.value == 1,
                      subscription.subscriptionPeriod.unit == (plan == .monthly ? .month : .year) else { continue }
                var eligible = false
                if let intro = subscription.introductoryOffer, intro.paymentMode == .freeTrial,
                   intro.periodCount == 1,
                   (intro.period.unit == .week && intro.period.value == 1 ||
                    intro.period.unit == .day && intro.period.value == 7) {
                    eligible = await subscription.isEligibleForIntroOffer
                }
                result.append(Offer(id: plan, product: product, weekTrial: eligible))
            }
            if !Task.isCancelled { offers = result }
        } catch {
            if !Task.isCancelled { offers = [] }
        }
    }

    func purchase(_ offer: Offer) async {
        guard !unlocked else { return }
        await requestPurchase(offer)
    }

    #if OUTILS || DEBUG
    // Dans le bac à sable, un membre peut aussi tester l’autre formule. Le Pass offert reste indépendant.
    func testPurchase(_ offer: Offer) async {
        guard !preview, access.hasGift || activePlan != nil, activePlan != offer.id else { return }
        await requestPurchase(offer)
        await loadOffers()
    }
    #endif

    private func requestPurchase(_ offer: Offer) async {
        guard checked, access.checked, !busy, !loading,
              offers.contains(where: { $0.product.id == offer.product.id }) else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            switch try await offer.product.purchase() {
            case .success(.verified(let transaction)):
                guard transaction.productID == offer.product.id else { throw StoreKitError.unknown }
                await refresh()
                await transaction.finish()
                if activePlan == nil { message = String(localized: "Aucun abonnement actif trouvé.") }
            case .success(.unverified):
                message = String(localized: "Apple n’a pas pu vérifier cet achat.")
            case .pending:
                message = String(localized: "Achat en attente de confirmation par Apple.")
            case .userCancelled:
                break
            @unknown default:
                throw StoreKitError.unknown
            }
        } catch StoreKitError.userCancelled {
            return
        } catch {
            message = String(localized: "Achat impossible pour le moment. Réessayez plus tard.")
        }
    }

    func restore() async {
        guard !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            try await AppStore.sync()
            await refresh()
            if activePlan == nil { message = String(localized: "Aucun abonnement actif trouvé.") }
        } catch StoreKitError.userCancelled {
            return
        } catch {
            message = String(localized: "Restauration impossible. Vérifiez votre connexion et réessayez.")
        }
    }
}
