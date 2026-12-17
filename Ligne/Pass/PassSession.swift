import LigneCore
import SwiftUI

extension PassStore {
    var displayedLanguage: String {
        L10n.isFunIdentifier(language) && !unlocked ? "fr" : language
    }

    var needsLanguageRestart: Bool {
        // La sélection elle-même est observable, y compris si elle change sur la page du Pass.
        if language.isEmpty { return AppLanguage.needsRestart }
        return displayedLanguage != AppLanguage.current
    }
}

/// La langue du guidage suit le droit effectif. Un simple réglage iOS n'autorise jamais le français fun.
struct PassSession: ViewModifier {
    let model: AppModel
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase

    private var pass: PassStore { model.networkPass }
    private var language: String {
        if pass.funEnabled { return L10n.funIdentifier }
        return L10n.isFunIdentifier(AppLanguage.current) ? "fr" : AppLanguage.current
    }

    func body(content: Content) -> some View {
        let local = pass.funEnabled || L10n.isFunIdentifier(AppLanguage.current)
        content
            .environment(\.locale, local ? Locale(identifier: language) : locale)
            .onChange(of: language, initial: true) { _, value in L10n.use(language: value) }
            .onChange(of: pass.checked && pass.access.checked && !pass.unlocked, initial: true) { _, locked in
                if locked && L10n.isFunIdentifier(pass.language) { pass.chooseLanguage("fr") }
            }
            .task(id: "\(model.account.sessionID)-\(phase == .active)") {
                guard phase == .active else { return }
                repeat {
                    await pass.access.refresh()
                    guard model.account.isSignedIn else { return }
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                } while !Task.isCancelled
            }
            .task(id: pass.access.nextCheck) {
                guard let end = pass.access.nextCheck else { return }
                do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) } catch { return }
                pass.access.clearExpired()
            }
    }
}
