#!/usr/bin/env python3
"""Verdict du contrôle de localisation au simulateur (job « carte » de la CI).

L'app de développement, lancée avec « -auditLocalisation » (Ligne/App/AuditLocalisation.swift), note dans un fichier
chaque démarrage et arrêt de suivi de position, avec qui le demande (la classe du délégué du gestionnaire : l'app,
ou une bibliothèque comme Mapbox). Le test d'interface ouvre l'onglet Carte, un autre onglet, puis met l'app en
arrière-plan, sans trajet guidé. La règle de l'app : jamais de localisation hors d'un trajet guidé, sauf l'onglet
Carte au premier plan. Ce script dit si elle tient.

Usage : audit_localisation.py <relevé> [<résumé markdown>]
Code de sortie : 0 si tout va bien ; 1 si un problème est trouvé, ou si le contrôle ne prouve rien (pas de relevé,
localisation jamais autorisée, carte jamais ouverte).
"""
import sys
from pathlib import Path

# Après avoir quitté l'onglet Carte, un suivi d'une bibliothèque a ce délai pour s'arrêter.
GRACE = 5.0
ALWAYS_BAD = {
    "startMonitoringSignificantLocationChanges": "suit les changements de position importants (même app fermée)",
    "startMonitoringVisits": "suit les lieux visités (même app fermée)",
    "startMonitoringForRegion": "surveille une zone (même app fermée)",
    "requestAlwaysAuthorization": "demande la localisation « Toujours »",
}


def seconds(clock):
    hours, minutes, rest = clock.split(":")
    return int(hours) * 3600 + int(minutes) * 60 + float(rest)


def parse(text):
    events = []
    for raw in text.splitlines():
        parts = [part.strip() for part in raw.split(" | ", 4)]
        if len(parts) != 5:
            continue
        clock, context, owner, action, detail = parts
        try:
            at = seconds(clock)
        except ValueError:
            continue
        events.append({"clock": clock, "at": at, "background": context == "arrière-plan", "owner": owner,
                       "action": action, "detail": detail, "raw": raw})
    return events


def is_app(owner):
    """L'app elle-même (module Ligne) ; tout le reste vient d'une bibliothèque."""
    return owner == "app" or owner.startswith("Ligne.") or owner.startswith("_TtC5Ligne")


def check(events):
    """(problèmes, raisons pour lesquelles le contrôle ne prouve rien)."""
    problems = []
    tab = "trajet"
    left_map_at = None
    authorized = False
    map_opened = False
    map_tracked = False
    managers = {}  # gestionnaire -> {"owner", "updating", "background"}

    def problem(event, text):
        problems.append(f"{event['clock']} — {event['owner']} : {text}")

    def stale_library_tracking(now, event):
        if tab == "carte" or left_map_at is None or now - left_map_at <= GRACE:
            return
        for state in managers.values():
            if (state["updating"] or state["heading"]) and not is_app(state["owner"]) and not state.get("flagged"):
                state["flagged"] = True
                problems.append(f"{event['clock']} — {state['owner']} : suit toujours la position "
                                f"{now - left_map_at:.0f} s après avoir quitté l'onglet Carte")

    for event in events:
        action, owner = event["action"], event["owner"]
        # Une demande refusée par le garde-fou de l'app n'a rien démarré (elle figure dans le résumé).
        if action.startswith("bloqué"):
            continue
        stale_library_tracking(event["at"], event)
        if action == "note":
            detail = event["detail"]
            if "autorisation : pendant l'utilisation" in detail or "autorisation : toujours" in detail:
                authorized = True
            if detail.startswith("onglet "):
                tab = detail.split()[1]
                if tab == "carte":
                    map_opened = True
                    left_map_at = None
                else:
                    left_map_at = event["at"]
            elif detail.startswith("app en arrière-plan"):
                for state in managers.values():
                    if state["updating"] and state["background"]:
                        problems.append(f"{event['clock']} — {state['owner']} : suit la position en arrière-plan")
            continue

        manager = event["detail"]
        state = managers.setdefault(manager, {"owner": owner, "updating": False, "heading": False, "background": False})
        state["owner"] = owner
        name = action.split(" ")[0]
        if name in ALWAYS_BAD:
            problem(event, ALWAYS_BAD[name])
        elif action == "allowsBackgroundLocationUpdates = oui":
            state["background"] = True
            problem(event, "autorise le suivi de la position en arrière-plan, sans trajet guidé")
        elif action == "allowsBackgroundLocationUpdates = non":
            state["background"] = False
        elif name == "startUpdatingLocation":
            state["updating"] = True
            if tab == "carte":
                map_tracked = True
            if event["background"]:
                problem(event, "démarre un suivi de la position en arrière-plan")
            elif tab != "carte" and not is_app(owner):
                state["flagged"] = True
                problem(event, f"démarre un suivi de la position hors de l'onglet Carte (onglet {tab})")
        elif name == "stopUpdatingLocation":
            state["updating"] = False
            if not state["heading"]:
                state.pop("flagged", None)
        elif name == "startUpdatingHeading":
            state["heading"] = True
            if event["background"] and not is_app(owner):
                problem(event, "démarre le suivi du cap (boussole) en arrière-plan")
            elif tab != "carte" and not is_app(owner):
                state["flagged"] = True
                problem(event, f"démarre le suivi du cap (boussole) hors de l'onglet Carte (onglet {tab})")
        elif name == "stopUpdatingHeading":
            state["heading"] = False
            if not state["updating"]:
                state.pop("flagged", None)
        elif name == "requestLocation" and tab == "carte":
            map_tracked = True

    if events:
        stale_library_tracking(events[-1]["at"], events[-1])

    inconclusive = []
    if not events:
        inconclusive.append("relevé vide")
    else:
        if not authorized:
            inconclusive.append("la localisation n'a jamais été autorisée au simulateur")
        if not map_opened:
            inconclusive.append("l'onglet Carte n'a pas été ouvert")
        elif authorized and not map_tracked:
            inconclusive.append("la carte n'a jamais demandé la position (le test n'a peut-être pas vu la vraie carte)")
    return problems, inconclusive


def blocked_calls(events):
    """Les demandes refusées par le garde-fou de l'app, comptées par qui et quoi."""
    counts = {}
    for event in events:
        if event["action"].startswith("bloqué"):
            key = f"{event['owner']} ({event['action'].removeprefix('bloqué : ')})"
            counts[key] = counts.get(key, 0) + 1
    return [f"{key} ×{count}" if count > 1 else key for key, count in counts.items()]


def report(events, problems, inconclusive):
    owners = sorted({e["owner"] for e in events if e["action"] != "note" and not e["action"].startswith("bloqué")})
    blocked = blocked_calls(events)
    lines = ["### Contrôle de la localisation (simulateur)", ""]
    if problems:
        lines.append(f"❌ {len(problems)} problème(s) : la règle « jamais de localisation hors d'un trajet guidé, "
                     "sauf l'onglet Carte au premier plan » n'est pas tenue.")
        lines += [f"- {p}" for p in problems]
    elif inconclusive:
        lines.append("⚠️ Contrôle non concluant : " + " ; ".join(inconclusive) + ".")
    else:
        lines.append("✅ Rien ne suit la position hors de l'onglet Carte, ni en arrière-plan.")
    if owners:
        lines += ["", "Qui a touché à la localisation : " + ", ".join(owners) + "."]
    if blocked:
        lines += ["", "Refusé par le garde-fou de l'app : " + " ; ".join(blocked) + "."]
    lines += ["", "<details><summary>Relevé complet</summary>", "", "```"]
    lines += [e["raw"] for e in events] or ["(vide)"]
    lines += ["```", "", "</details>"]
    return "\n".join(lines)


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    path = Path(argv[1])
    text = path.read_text(encoding="utf-8") if path.exists() else ""
    events = parse(text)
    problems, inconclusive = check(events)
    if not path.exists():
        inconclusive = [f"pas de relevé ({path.name} absent)"]
    summary = report(events, problems, inconclusive)
    print(summary)
    for problem in problems:
        print(f"::error::Localisation : {problem}")
    if not problems and inconclusive:
        print("::error::Contrôle de la localisation non concluant : " + " ; ".join(inconclusive))
    if len(argv) > 2:
        with open(argv[2], "a", encoding="utf-8") as handle:
            handle.write(summary + "\n")
    return 1 if problems or inconclusive else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
