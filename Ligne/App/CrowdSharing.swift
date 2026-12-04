import Foundation

/// Le partage à bord : pendant un trajet guidé, la position de la rame (ligne, direction, positions GPS), sans compte
/// ni identifiant de l'iPhone. Activé par défaut ; la première fois à bord, une carte le dit avec « Ne pas partager »,
/// et le réglage se change dans Réglages. Un « non » donné avant la version 1.2 reste un « non ».
enum CrowdSharing {
    static let enabledKey = "crowd.sharing"
    static let askedKey = "crowd.asked"
    static let enabledByDefault = true

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? enabledByDefault }
    static var wasAsked: Bool { UserDefaults.standard.bool(forKey: askedKey) }

    static func answer(_ share: Bool) {
        UserDefaults.standard.set(share, forKey: enabledKey)
        UserDefaults.standard.set(true, forKey: askedKey)
    }
}
