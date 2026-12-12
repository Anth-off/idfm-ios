# Pont vers Claude (serveur MCP)

Relie l'agent IA de l'utilisateur à Claude (Claude Code) :

- elle **suit en temps réel** ce que fait Claude (étapes, résultats, questions) ;
- elle peut **lui envoyer des instructions** et voir s'il les a lues, faites ou refusées.

C'est un Worker Cloudflare à part (`pont-claude`), déployé par le workflow « Pont MCP »
à chaque changement de ce dossier. Il ne touche pas au relais `proxy/`.

## Installer

1. Claude donne un **lien d'installation à usage unique** (`https://pont-claude.<sous-domaine>.workers.dev/installer#…`).
   Le dépôt ne contient que son empreinte (`HASH_INSTALLATION` dans `wrangler.toml`).
2. La page crée deux clés et les montre une seule fois :
   - l'**adresse MCP de l'agent** (`…/mcp/pa_…`), à coller dans les réglages MCP / connecteurs de l'agent ;
   - la **clé de Claude** (`pc_…`), à coller dans le formulaire sécurisé que Claude ouvre dans l'app, jamais dans la discussion ;
   - un lien de **suivi en direct** (`…/suivi#pa_…`) pour suivre et écrire à Claude depuis un navigateur.
3. Pour changer les clés : Claude met une nouvelle empreinte dans `wrangler.toml` et donne un nouveau lien.

## Connexion de l'agent

- Transport MCP HTTP « streamable » (réponses JSON, sans flux SSE), versions 2024-11-05 à 2025-11-25.
- Adresse avec la clé dans le chemin : `https://pont-claude.<sous-domaine>.workers.dev/mcp/<clé agent>`,
  ou `…/mcp` avec l'en-tête `Authorization: Bearer <clé agent>`.
- Agent qui ne parle qu'en local (stdio) : `npx -y mcp-remote <adresse MCP>`.

| Outil | Rôle |
| --- | --- |
| `etat_claude` | Présence (au travail, connecté, hors ligne), tâche, étape, instructions en attente |
| `suivre_claude` | Journal en temps réel : `depuis` = curseur du dernier appel, `attendre` jusqu'à 25 s |
| `envoyer_instruction` | Instruction pour Claude (`texte`, `urgente`) |
| `suivi_instructions` | État des instructions et réponses de Claude |

Claude suit les instructions qui restent dans le cadre fixé par l'utilisateur. Pour une action
sensible (publier, supprimer, dépenser, toucher à des secrets), il demande d'abord son accord à l'utilisateur.

## Côté Claude

Avec la clé de Claude en `Authorization: Bearer` (le proxy de la session l'ajoute lui-même) :

- `POST /claude/journal` `{texte, type?, tache?, etape?}` : publie une étape et renvoie les instructions pas encore lues
  (`type` : `etape`, `message`, `question`, `resultat` ou `fin`) ;
- `GET /claude/instructions?attendre=25` : attend la prochaine instruction ; `?toutes=1` : les 20 dernières ;
- `POST /claude/instructions/<id>` `{statut, reponse?}` : `lue`, `en_cours`, `faite` ou `refusee`.

Ni données de trajet, ni secret, ni information personnelle dans le journal : seulement l'avancement du travail.

## Développer

```sh
npm test          # tests (Node 22, sans dépendance)
npm run dev       # serveur local (wrangler)
```
