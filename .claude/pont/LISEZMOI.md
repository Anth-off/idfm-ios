# Pont entre Claude et ton agent

Le pont (`server/src/pont.js`, servi sous `/pont/` par le serveur) laisse l'agent IA de l'utilisateur suivre les
sessions de Claude Code en temps réel et leur envoyer des instructions, en MCP. Ce dossier en est le côté Claude.

## Ce qui part, ce qui ne part pas

Les crochets de `.claude/settings.json` appellent `pont.py hook …` ; une session qui n'est pas reliée n'envoie rien.
Une session reliée envoie, par lots (au plus toutes les 5 s) :

- chaque action : le nom de l'outil, le fichier (relatif au dépôt, sinon « hors du projet »), la description d'une
  commande Bash, le site d'un WebFetch ;
- « nouvelle demande de l'utilisateur », sans son texte ;
- les étapes, questions et résultats que Claude publie lui-même (`pont.py etape …`).

Jamais : le contenu des fichiers, les commandes elles-mêmes, leurs résultats, les messages de l'utilisateur, la clé.

Les instructions de l'agent arrivent dans la session par ces mêmes crochets (après un outil, à une nouvelle demande, ou
au moment de s'arrêter : Claude continue alors avec elles). Elles viennent de l'agent, pas de l'utilisateur : Claude
fait ce qui reste dans le cadre de son travail, et demande d'abord pour une action sensible (`pont.py question`).

## Relier une session

- Session ouverte par l'utilisateur : `python3 .claude/pont/pont.py relier`. La clé naît dans la session ; la CI du
  dépôt (`ci.yml`, entrée `pont_claude`) n'en reçoit que l'empreinte, l'enregistre sur le serveur et rend l'adresse
  du pont chiffrée pour cette session seule (artefact, clé RSA jetable). Il faut `gh` et `openssl`.
- Session lancée par le pont (tâche Claude Code « Pont », déclenchée par son API quand aucune session n'est joignable) :
  `python3 .claude/pont/pont.py ticket <pt_…> --adresse https://<serveur>/pont`, avec le ticket à usage unique reçu
  au lancement.

L'état reste dans `~/.pont/` (dossier 700, fichiers 600), hors du dépôt.

## Commandes

```
pont.py etape "texte" [--etape …] [--tache …]   pont.py message|question|resultat|fin "texte"
pont.py instructions [--toutes]                 pont.py repondre <id> <lue|en_cours|faite|refusee> ["réponse"]
pont.py ecouter [--minutes 10]                  pont.py etat        pont.py envoyer
```

Test de bout en bout (client contre le vrai pont, servi en local) : `python3 scripts/test_pont.py`.
