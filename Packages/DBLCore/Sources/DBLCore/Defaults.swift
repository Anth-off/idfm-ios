import Foundation

/// Configuration de départ, modifiable dans l'app.
public enum Defaults {
    public static let breakdownReasons = [
        "Bourrage",
        "Capteur / cellule",
        "Manque consommable",
        "Erreur machine",
        "Mécanique",
        "Électrique",
        "Impression / informatique",
        "Autre",
    ]

    public static let trashActionName = "Vider les poubelles"

    /// Causes proposées pour un arrêt de prod sans panne liée.
    public static let stopReasons = [
        "Changement de palette",
        trashActionName,
        "Convoyeur",
        "Manque de cartons",
        "Autre",
    ]

    public static func consumables(for kind: MachineKind) -> [Consumable] {
        switch kind {
        case .printer:
            return [
                Consumable(name: "Papier", symbol: "doc.text.fill", usesPallets: true),
                Consumable(name: "Toner", symbol: "drop.fill", usesPallets: false),
            ]
        case .lidder:
            return [Consumable(name: "Coiffes", symbol: "square.stack.3d.up.fill", usesPallets: true)]
        case .separator:
            return [Consumable(name: "Séparateurs", symbol: "rectangle.split.3x1.fill", usesPallets: true)]
        case .other:
            return []
        }
    }

    public static func setup() -> Setup {
        Setup(
            machines: [
                Machine(name: "Imprimante 1", kind: .printer, consumables: consumables(for: .printer)),
                Machine(name: "Imprimante 2", kind: .printer, consumables: consumables(for: .printer)),
                Machine(name: "Jivaro", kind: .lidder, consumables: consumables(for: .lidder)),
                Machine(name: "C56", kind: .lidder, consumables: consumables(for: .lidder)),
                Machine(name: "ID Pack", kind: .separator, consumables: consumables(for: .separator)),
            ],
            customActions: [
                CustomAction(name: trashActionName, symbol: "trash.fill"),
                CustomAction(name: "Appel maintenance", symbol: "wrench.and.screwdriver.fill"),
                CustomAction(name: "Nettoyage", symbol: "sparkles"),
            ],
            breakdownReasons: breakdownReasons
        )
    }

    /// Icônes proposées pour les consommables et les actions.
    public static let symbols = [
        "doc.text.fill",
        "square.stack.3d.up.fill",
        "rectangle.split.3x1.fill",
        "shippingbox.fill",
        "cube.fill",
        "archivebox.fill",
        "tray.full.fill",
        "drop.fill",
        "flame.fill",
        "tag.fill",
        "barcode",
        "scroll.fill",
        "cylinder.fill",
        "paperclip",
        "printer.fill",
        "bolt.fill",
        "wrench.and.screwdriver.fill",
        "sparkles",
        "hammer.fill",
        "phone.fill",
        "person.2.fill",
        "cart.fill",
        "trash.fill",
        "star.fill",
        "flag.fill",
        "bell.fill",
    ]
}
