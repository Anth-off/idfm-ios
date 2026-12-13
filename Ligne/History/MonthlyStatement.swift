import LigneCore
import SwiftUI
import UIKit
import UserNotifications

/// Le relevé mensuel des trajets et dépenses, en PDF, à transmettre à son employeur (remboursement de 50 %).
/// C'est une estimation : la facture officielle reste celle d'Île-de-France Mobilités.
enum MonthlyStatement {
    static func pdf(month: Date, trips: [TripRecord], pass: TransportPass, reduced: Bool, holder: String?) -> URL? {
        let calendar = Expenses.calendar
        let inMonth = trips.filter { calendar.isDate($0.start, equalTo: month, toGranularity: .month) }.sorted { $0.start < $1.start }
        let summary = Expenses.month(month, trips: trips, pass: pass, reduced: reduced, calendar: calendar)
        // Une correspondance ne se paie pas deux fois (le total du mois non plus).
        let prices = Expenses.prices(of: inMonth, pass: pass, reduced: reduced)
        let page = CGRect(x: 0, y: 0, width: 595.2, height: 841.8)
        let margin: CGFloat = 44
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: String(localized: "Relevé de transports \(title(month))"),
                               kCGPDFContextCreator as String: AppInfo.name]
        let renderer = UIGraphicsPDFRenderer(bounds: page, format: format)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Releve-transports-\(fileStamp(month)).pdf")

        func attributes(_ size: CGFloat, _ weight: UIFont.Weight = .regular, _ color: UIColor = .black) -> [NSAttributedString.Key: Any] {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            return [.font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: paragraph]
        }
        func draw(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, _ attrs: [NSAttributedString.Key: Any]) {
            (text as NSString).draw(in: CGRect(x: x, y: y, width: width, height: 18), withAttributes: attrs)
        }
        let columns: [(title: String, x: CGFloat, width: CGFloat)] = [
            (String(localized: "Date"), margin, 62), (String(localized: "Heure"), margin + 64, 40), (String(localized: "Trajet"), margin + 108, 250),
            (String(localized: "Lignes"), margin + 362, 90), (String(localized: "Prix"), margin + 456, 52),
        ]

        do {
            try renderer.writePDF(to: url) { context in
                var y: CGFloat = 0
                func tableHeader() {
                    for column in columns { draw(column.title, x: column.x, y: y, width: column.width, attributes(9, .semibold, .darkGray)) }
                    y += 16
                    UIColor.lightGray.setFill()
                    UIRectFill(CGRect(x: margin, y: y - 3, width: page.width - 2 * margin, height: 0.5))
                }
                context.beginPage()
                y = margin
                draw(String(localized: "Relevé de transports · \(title(month))"), x: margin, y: y, width: page.width - 2 * margin, attributes(20, .bold))
                y += 30
                var subtitle = String(localized: "Titre : \(pass.title)\(reduced ? String(localized: " (tarif réduit)") : "")")
                if let holder, !holder.isEmpty { subtitle = "\(holder) · " + subtitle }
                draw(subtitle, x: margin, y: y, width: page.width - 2 * margin, attributes(11, .regular, .darkGray))
                y += 16
                draw(String(localized: "Édité le \(Date().formatted(.dateTime.day().month(.wide).year().locale(L10n.locale))) par \(AppInfo.name)"),
                     x: margin, y: y, width: page.width - 2 * margin, attributes(9, .regular, .gray))
                y += 30
                tableHeader()
                for trip in inMonth {
                    if y > page.height - margin - 90 {
                        context.beginPage()
                        y = margin
                        tableHeader()
                    }
                    let price: String
                    if let fare = prices[trip.id], let amount = fare.amount {
                        price = !fare.isConnection ? euros(amount) : (fare.isFree ? String(localized: "correspondance") : "+" + euros(amount))
                    } else {
                        price = String(localized: "inclus")
                    }
                    let route = trip.destination.isEmpty ? String(localized: "Entrée à \(LigneFormat.shortName(trip.origin))")
                        : "\(LigneFormat.shortName(trip.origin)) → \(LigneFormat.shortName(trip.destination))"
                    let lines = trip.lines.map(\.displayName).joined(separator: ", ")
                    let values = [trip.start.formatted(.dateTime.day().month(.twoDigits).locale(L10n.locale)),
                                  LigneFormat.time(trip.start), route, lines.isEmpty ? "—" : lines, price]
                    for (column, value) in zip(columns, values) { draw(value, x: column.x, y: y, width: column.width, attributes(9)) }
                    y += 15
                }
                y += 14
                UIColor.black.setFill()
                UIRectFill(CGRect(x: margin, y: y - 6, width: page.width - 2 * margin, height: 0.8))
                let total: String
                if pass.isFlatRate, let perTrip = summary.costPerTrip {
                    total = String(localized: "\(pass.title) : \(euros(summary.spent)) pour le mois · \(summary.trips) trajets (\(euros(perTrip)) par trajet)")
                } else {
                    total = String(localized: "Total du mois : \(euros(summary.spent)) · \(summary.trips) trajet\(summary.trips > 1 ? "s" : "")")
                        + (pass == .libertePlus ? String(localized: " (plafond journalier appliqué)") : "")
                }
                draw(total, x: margin, y: y, width: page.width - 2 * margin, attributes(12, .bold))
                y += 34
                let note = String(localized: "Estimation établie d'après les trajets enregistrés dans l'app, aux tarifs Île-de-France Mobilités 2026. ")
                    + String(localized: "Pour un remboursement par l'employeur, le justificatif officiel est l'attestation ou la facture disponible ")
                    + String(localized: "dans votre espace personnel Île-de-France Mobilités.")
                (note as NSString).draw(in: CGRect(x: margin, y: y, width: page.width - 2 * margin, height: 60),
                                        withAttributes: [.font: UIFont.systemFont(ofSize: 8.5), .foregroundColor: UIColor.gray])
            }
            return url
        } catch {
            return nil
        }
    }

    static func euros(_ value: Double) -> String {
        LigneFormat.fare(cents: Int((value * 100).rounded()))
    }

    static func title(_ month: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.timeZone = Expenses.calendar.timeZone
        formatter.dateFormat = "LLLL yyyy"
        return formatter.string(from: month).capitalized
    }

    private static func fileStamp(_ month: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = Expenses.calendar.timeZone
        formatter.dateFormat = "yyyy-MM"
        return formatter.string(from: month)
    }
}

/// Le conseil de titre, chaque mois le 26 à 18 h 40 : « le Navigo Mois vous aurait coûté 14 € de moins ».
@MainActor
enum PassAdviceReminder {
    static func reschedule() async {
        let center = UNUserNotificationCenter.current()
        let id = "conseil-titre"
        center.removePendingNotificationRequests(withIdentifiers: [id])
        let defaults = UserDefaults.standard
        let pass = TransportPass(rawValue: defaults.string(forKey: "history.pass") ?? "") ?? .libertePlus
        let summary = Expenses.month(Date(), trips: TripHistory.shared.allTrips, pass: pass, reduced: defaults.bool(forKey: "history.reduced"))
        guard let advice = PassAdvice.saving(in: summary, current: pass) else { return }
        var components = Expenses.calendar.dateComponents([.year, .month], from: Date())
        components.day = 26
        components.hour = 18
        components.minute = 40
        guard let date = Expenses.calendar.date(from: components), date > Date() else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Votre titre de transport")
        content.body = String(localized: "Avec vos trajets de ce mois, \(advice.pass.title) vous aurait coûté \(MonthlyStatement.euros(advice.amount)) de moins.")
        content.sound = .default
        let trigger = UNCalendarNotificationTrigger(dateMatching: Expenses.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date), repeats: false)
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}

/// La feuille de partage d'iOS (pour envoyer le relevé PDF).
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct SharedFile: Identifiable {
    let id = UUID()
    let url: URL
}
