import Foundation
import UIKit
import VoiceCore

/// Rapport PDF et fichier LISEZMOI joints aux enregistrements : ce qui a été enregistré, quand,
/// comment vérifier que rien n'a été modifié.
enum EvidenceReport {
    // MARK: - PDF

    static func pdf(for session: RecordingSession, store: SessionStore) -> Data {
        let page = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: "Rapport d'enregistrement – \(session.displayTitle)",
            kCGPDFContextCreator as String: "Témoin \(DeviceInfo.appVersion)",
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: page, format: format)
        return renderer.pdfData { context in
            let composer = PDFComposer(context: context, page: page, footer: "Témoin · \(session.displayTitle)")
            write(session, store: store, into: composer)
        }
    }

    private static func write(_ session: RecordingSession, store: SessionStore, into pdf: PDFComposer) {
        let zone = session.timeZone
        pdf.newPage()
        pdf.text("Rapport d'enregistrement", font: .systemFont(ofSize: 22, weight: .bold), spacingAfter: 2)
        pdf.text(session.displayTitle, font: .systemFont(ofSize: 14, weight: .medium), color: .darkGray, spacingAfter: 2)
        pdf.text(
            "Document produit le \(TemoinFormat.full(Date(), timeZone: zone)) par l'app Témoin \(DeviceInfo.appVersion).",
            font: .systemFont(ofSize: 9), color: .gray, spacingAfter: 14
        )

        // Enregistrement
        pdf.heading("Enregistrement")
        pdf.row("Début", TemoinFormat.full(session.startedAt, timeZone: zone))
        if let end = session.endedAt {
            pdf.row("Fin", TemoinFormat.full(end, timeZone: zone))
        }
        pdf.row("Durée enregistrée", TemoinFormat.duration(session.originalDuration) + (session.pauses.isEmpty ? "" : " (pauses non comprises)"))
        if !session.pauses.isEmpty {
            let lines = session.pauses.map { pause -> String in
                let start = TemoinFormat.clock(pause.start, timeZone: zone)
                let end = pause.end.map { TemoinFormat.clock($0, timeZone: zone) } ?? "fin"
                return "\(start) → \(end) : \(pause.reason.label)"
            }
            pdf.row("Pauses (rien n'est enregistré)", lines.joined(separator: "\n"))
        }
        pdf.row("Appareil", "\(session.device.model) · \(session.device.system) · Témoin \(session.device.appVersion)")
        if let location = session.location {
            var text = String(format: "%.5f, %.5f (± %.0f m)", location.latitude, location.longitude, location.accuracy)
            if let address = location.address { text = address + "\n" + text }
            pdf.row("Lieu au début", text)
        }
        if session.recovered {
            pdf.note("L'enregistrement s'est arrêté brutalement (batterie vide, app fermée par iOS…). Tout ce qui avait été écrit jusque-là a été récupéré ; l'heure de fin est celle de la dernière écriture.")
        }
        pdf.space(8)

        // Fichiers
        pdf.heading("Fichiers et empreintes SHA-256")
        let original = store.originalURL(for: session)
        pdf.row("original.aac", "Enregistrement intégral, jamais modifié depuis l'arrêt. AAC \(session.bitRate / 1000) kb/s, \(Int(session.sampleRate / 1000)) kHz, mono. \(TemoinFormat.size(store.fileSize(original))).")
        pdf.row("Empreinte", session.originalSHA256 ?? "non calculée", monospaced: true)
        if session.condensedFileName != nil {
            let condensed = store.condensedURL(for: session)
            let engine = session.cleaningEngine?.label ?? "aucun traitement"
            var description = "Les passages avec des voix, mis bout à bout"
            description += session.markers ? ", séparés par un bip court" : ""
            description += ". Traitement : \(engine). Durée : \(TemoinFormat.duration(session.condensedDuration ?? 0)). \(TemoinFormat.size(store.fileSize(condensed)))."
            pdf.row("voix.m4a", description)
            pdf.row("Empreinte", session.condensedSHA256 ?? "non calculée", monospaced: true)
        } else if session.status == .ready {
            pdf.row("voix.m4a", "Aucun passage avec des voix n'a été détecté : seul l'original existe.")
        }
        pdf.text(
            "Une empreinte SHA-256 identifie un fichier : la moindre modification la change complètement. Pour la recalculer : « shasum -a 256 original.aac » (Mac, Linux) ou « certutil -hashfile original.aac SHA256 » (Windows).",
            font: .systemFont(ofSize: 9), color: .darkGray, spacingAfter: 14
        )

        // Horodatage
        pdf.heading("Horodatage certifié (RFC 3161)")
        if let stamp = session.timestamp {
            pdf.row("Autorité", "\(stamp.authority.name) (\(stamp.authority.url.host ?? ""))")
            pdf.row("Date certifiée", TemoinFormat.full(stamp.time, timeZone: zone))
            pdf.row("Numéro de série", stamp.serialNumber, monospaced: true)
            if let policy = stamp.policy { pdf.row("Politique", policy, monospaced: true) }
            pdf.row("Empreinte horodatée", stamp.digest, monospaced: true)
            pdf.row("Jeton", "horodatage.tsr")
            pdf.text(
                "Un organisme indépendant a signé l'empreinte de original.aac à cette date : le fichier existait alors sous cette forme exacte et n'a pas été modifié depuis. Seule l'empreinte a été envoyée, jamais le son. Vérification : « openssl ts -verify -data original.aac -in horodatage.tsr -CAfile <certificats racines> » (voir LISEZMOI.txt).",
                font: .systemFont(ofSize: 9), color: .darkGray, spacingAfter: 14
            )
        } else {
            let reason = session.timestampError ?? "Horodatage désactivé dans les réglages."
            pdf.text("Pas d'horodatage certifié pour cet enregistrement. \(reason)", font: .systemFont(ofSize: 10), spacingAfter: 14)
        }

        // Passages
        pdf.heading("Passages avec des voix")
        if session.segments.isEmpty {
            pdf.text("Aucun.", font: .systemFont(ofSize: 10), spacingAfter: 14)
        } else {
            pdf.text(
                "\(session.segments.count) passage\(session.segments.count > 1 ? "s" : ""), \(TemoinFormat.duration(session.voiceDuration)) au total. Heures réelles (\(zone.identifier)) ; positions en minutes:secondes.",
                font: .systemFont(ofSize: 10), spacingAfter: 6
            )
            let widths: [CGFloat] = [0.07, 0.29, 0.24, 0.20, 0.20]
            pdf.tableRow(["N°", "Heure", "Dans l'original", "Dans voix.m4a", "Durée"], widths: widths, header: true)
            for (index, segment) in session.segments.enumerated() {
                let start = TemoinFormat.clock(session.date(atOriginalTime: segment.start), timeZone: zone)
                let end = TemoinFormat.clock(session.date(atOriginalTime: segment.end), timeZone: zone)
                let passage = session.passages.first { abs($0.originalStart - segment.start) < 0.05 }
                let inVoices = passage.map { "\(TemoinFormat.timer($0.condensedStart)) → \(TemoinFormat.timer($0.condensedEnd))" } ?? "–"
                pdf.tableRow(
                    [
                        "\(index + 1)",
                        "\(start) → \(end)",
                        "\(TemoinFormat.timer(segment.start)) → \(TemoinFormat.timer(segment.end))",
                        inVoices,
                        TemoinFormat.duration(segment.duration),
                    ],
                    widths: widths,
                    header: false,
                    shaded: index % 2 == 1
                )
            }
            pdf.space(14)
        }

        // Méthode
        pdf.heading("Méthode")
        let analysis = session.analysisSource == .file ? "après l'arrêt, sur le fichier original" : "pendant l'enregistrement"
        pdf.text(
            "Détection des voix par le classifieur de sons intégré à iOS (SoundAnalysis, Apple), \(analysis), par fenêtres d'environ une seconde. Sensibilité : \(session.sensitivity.label.lowercased()). Marges : \(format(session.margins.before)) s avant et \(format(session.margins.after)) s après chaque voix ; les blancs de moins de 3 s entre deux voix sont gardés.",
            font: .systemFont(ofSize: 10)
        )
        pdf.text(
            "Le fichier voix.m4a est fabriqué à partir de original.aac, qui n'est jamais modifié : il peut être refait à tout moment, avec d'autres réglages, et chaque passage se retrouve dans l'original grâce au tableau ci-dessus. Les heures sont celles de l'horloge de l'iPhone ; un repère est posé à chaque reprise après une pause.",
            font: .systemFont(ofSize: 10), spacingAfter: 14
        )

        let notes = session.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty {
            pdf.heading("Notes")
            pdf.text(notes, font: .systemFont(ofSize: 10), spacingAfter: 14)
        }

        pdf.rule()
        pdf.text(
            "Ce rapport décrit des fichiers ; ce n'est pas un avis juridique. L'usage d'un enregistrement fait à l'insu des personnes est encadré par la loi : faites-vous conseiller (avocat, syndicat, Défenseur des droits) avant de le produire, et ne le diffusez pas.",
            font: .systemFont(ofSize: 8.5), color: .gray
        )
    }

    private static func format(_ seconds: Double) -> String {
        String(format: "%.1f", seconds).replacingOccurrences(of: ".", with: ",")
    }

    // MARK: - LISEZMOI

    static func readme(for session: RecordingSession) -> String {
        let zone = session.timeZone
        var lines: [String] = []
        lines.append("TÉMOIN – \(session.displayTitle)")
        lines.append("Enregistré du \(TemoinFormat.full(session.startedAt, timeZone: zone))" + (session.endedAt.map { " au \(TemoinFormat.full($0, timeZone: zone))" } ?? ""))
        lines.append("")
        lines.append("CONTENU")
        lines.append("- original.aac : l'enregistrement intégral, jamais modifié depuis l'arrêt.")
        if session.condensedFileName != nil {
            lines.append("- voix.m4a : seulement les passages avec des voix, mis bout à bout et nettoyés" + (session.markers ? " (un bip court marque chaque coupure)." : "."))
        }
        lines.append("- rapport.pdf : dates, passages avec leurs heures réelles, empreintes, horodatage.")
        if session.timestamp != nil {
            lines.append("- horodatage.tsr : jeton d'horodatage certifié (RFC 3161) de original.aac.")
        }
        lines.append("- session.json : les mêmes informations, lisibles par un ordinateur.")
        lines.append("")
        lines.append("EMPREINTES SHA-256")
        lines.append("original.aac : \(session.originalSHA256 ?? "non calculée")")
        if let condensed = session.condensedSHA256 {
            lines.append("voix.m4a     : \(condensed)")
        }
        lines.append("")
        lines.append("VÉRIFIER QUE L'ORIGINAL N'A PAS ÉTÉ MODIFIÉ")
        lines.append("1. Recalculer l'empreinte et la comparer à celle ci-dessus :")
        lines.append("   Mac ou Linux : shasum -a 256 original.aac")
        lines.append("   Windows      : certutil -hashfile original.aac SHA256")
        if let stamp = session.timestamp {
            lines.append("2. Vérifier l'horodatage (\(stamp.authority.name), \(TemoinFormat.full(stamp.time, timeZone: zone))) avec OpenSSL :")
            lines.append("   Linux : openssl ts -verify -data original.aac -in horodatage.tsr -CAfile /etc/ssl/certs/ca-certificates.crt")
            lines.append("   Mac   : security find-certificate -a -p /System/Library/Keychains/SystemRootCertificates.keychain > racines.pem")
            lines.append("           openssl ts -verify -data original.aac -in horodatage.tsr -CAfile racines.pem")
            lines.append("   Le résultat attendu est « Verification: OK ». Pour lire le jeton : openssl ts -reply -in horodatage.tsr -text")
        }
        lines.append("")
        lines.append("Ce dossier ne constitue pas un avis juridique. Faites-vous conseiller avant de produire un enregistrement, et ne le diffusez pas.")
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Mise en page simple d'un PDF A4 : texte qui passe à la page suivante quand il le faut.
private final class PDFComposer {
    private let context: UIGraphicsPDFRendererContext
    private let page: CGRect
    private let footer: String
    private let margin: CGFloat = 48
    private var y: CGFloat = 0
    private var pageNumber = 0

    init(context: UIGraphicsPDFRendererContext, page: CGRect, footer: String) {
        self.context = context
        self.page = page
        self.footer = footer
    }

    private var width: CGFloat { page.width - margin * 2 }
    private var bottom: CGFloat { page.height - margin - 18 }

    func newPage() {
        context.beginPage()
        pageNumber += 1
        y = margin
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 8),
            .foregroundColor: UIColor.gray,
        ]
        let text = NSAttributedString(string: "\(footer) · page \(pageNumber)", attributes: attributes)
        text.draw(at: CGPoint(x: margin, y: page.height - margin + 4))
    }

    func space(_ height: CGFloat) {
        y += height
    }

    private func ensure(_ height: CGFloat) {
        if y + height > bottom { newPage() }
    }

    private func attributed(_ string: String, font: UIFont, color: UIColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 1.5
        return NSAttributedString(string: string, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ])
    }

    private func height(of text: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(text.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height)
    }

    func text(_ string: String, font: UIFont, color: UIColor = .black, spacingAfter: CGFloat = 6) {
        for paragraph in split(string, font: font) {
            let text = attributed(paragraph, font: font, color: color)
            let textHeight = height(of: text, width: width)
            ensure(textHeight)
            text.draw(with: CGRect(x: margin, y: y, width: width, height: textHeight), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            y += textHeight + 2
        }
        y += spacingAfter - 2
    }

    /// Découpe un texte trop long pour tenir sur une page.
    private func split(_ string: String, font: UIFont) -> [String] {
        let fullPage = bottom - margin
        var result: [String] = []
        var pending = [string]
        while let piece = pending.first {
            pending.removeFirst()
            if height(of: attributed(piece, font: font, color: .black), width: width) <= fullPage || piece.count < 200 {
                result.append(piece)
                continue
            }
            let middle = piece.index(piece.startIndex, offsetBy: piece.count / 2)
            let cut = piece[middle...].firstIndex(where: { $0 == " " || $0 == "\n" }) ?? middle
            pending.insert(String(piece[cut...]).trimmingCharacters(in: .whitespaces), at: 0)
            pending.insert(String(piece[..<cut]), at: 0)
        }
        return result
    }

    func heading(_ string: String) {
        ensure(40)
        text(string, font: .systemFont(ofSize: 13, weight: .semibold), spacingAfter: 6)
    }

    func note(_ string: String) {
        text("⚠︎ " + string, font: .systemFont(ofSize: 9.5, weight: .medium), color: UIColor(red: 0.6, green: 0.3, blue: 0, alpha: 1))
    }

    /// « Titre      valeur » sur deux colonnes.
    func row(_ key: String, _ value: String, monospaced: Bool = false) {
        let keyWidth: CGFloat = 140
        let keyText = attributed(key, font: .systemFont(ofSize: 9.5, weight: .medium), color: .darkGray)
        let valueFont: UIFont = monospaced ? .monospacedSystemFont(ofSize: 8.5, weight: .regular) : .systemFont(ofSize: 10)
        let valueText = attributed(value, font: valueFont, color: .black)
        let valueWidth = width - keyWidth - 8
        let rowHeight = max(height(of: keyText, width: keyWidth), height(of: valueText, width: valueWidth))
        ensure(rowHeight)
        keyText.draw(with: CGRect(x: margin, y: y, width: keyWidth, height: rowHeight), options: [.usesLineFragmentOrigin], context: nil)
        valueText.draw(with: CGRect(x: margin + keyWidth + 8, y: y, width: valueWidth, height: rowHeight), options: [.usesLineFragmentOrigin], context: nil)
        y += rowHeight + 5
    }

    func tableRow(_ cells: [String], widths: [CGFloat], header: Bool, shaded: Bool = false) {
        let font: UIFont = header ? .systemFont(ofSize: 8.5, weight: .semibold) : .monospacedDigitSystemFont(ofSize: 8.5, weight: .regular)
        let texts = cells.map { attributed($0, font: font, color: .black) }
        let columnWidths = widths.map { $0 * width }
        let rowHeight = zip(texts, columnWidths).map { height(of: $0, width: $1 - 6) }.max() ?? 10
        ensure(rowHeight + 6)
        if header || shaded {
            let fill = header ? UIColor(white: 0.88, alpha: 1) : UIColor(white: 0.96, alpha: 1)
            fill.setFill()
            UIRectFill(CGRect(x: margin, y: y, width: width, height: rowHeight + 6))
        }
        var x = margin
        for (text, columnWidth) in zip(texts, columnWidths) {
            text.draw(with: CGRect(x: x + 3, y: y + 3, width: columnWidth - 6, height: rowHeight), options: [.usesLineFragmentOrigin], context: nil)
            x += columnWidth
        }
        y += rowHeight + 6
    }

    func rule() {
        ensure(12)
        UIColor(white: 0.8, alpha: 1).setFill()
        UIRectFill(CGRect(x: margin, y: y + 4, width: width, height: 0.5))
        y += 12
    }
}
