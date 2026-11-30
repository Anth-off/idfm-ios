import Foundation

/// Le partage à bord : pendant un trajet guidé, la position de la rame (ligne, direction, positions GPS), sans compte
/// ni identifiant de l'iPhone, seulement si le voyageur l'a accepté. La question est posée une fois, à bord ; la
/// réponse se change dans Réglages.
enum CrowdSharing {
    static let enabledKey = "crowd.sharing"
    static let askedKey = "crowd.asked"

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    static var wasAsked: Bool { UserDefaults.standard.bool(forKey: askedKey) }

    static func answer(_ share: Bool) {
        UserDefaults.standard.set(share, forKey: enabledKey)
        UserDefaults.standard.set(true, forKey: askedKey)
    }
}
