#!/usr/bin/env bash
# Lancement ponctuel par le workflow Serveur, sur une installation existante.
set -euo pipefail
cd /opt/mon-reseau-idf
stage=$1
[[ "$stage" =~ ^/opt/mon-reseau-idf/\.pass-[0-9]+-[0-9]+$ ]]
test -f .env
test -d public
test -f docker-compose.yml

# Refuser d'écraser une modification de production étrangère au Pass.
compatible() {
  cmp -s "$stage/src/$1" "src/$1" || [[ "$(sha256sum "src/$1" | cut -d' ' -f1)" == "$2" ]]
}
compatible app.js 415e02e2db3cc1303e4a7d0ab693355722f261e71fe87f9361f10d5473397e25 ||
  { echo 'Version inattendue du service de comptes.'; exit 1; }
compatible db.js aacb5e346a02fc641ba01d22e82938c2f793b3b6a2bcbed7c0b97b885c88a728 ||
  { echo 'Version inattendue du stockage.'; exit 1; }
for file in pass.js pass-owner.js pairing.js; do
  [[ ! -e "src/$file" ]] || cmp -s "src/$file" "$stage/src/$file"
done
api() {
  docker compose exec -T api node --disable-warning=ExperimentalWarning "$@" </dev/null
}
api --input-type=module -e '
  import { DatabaseSync } from "node:sqlite";
  import { mkdirSync } from "node:fs";
  const dir = process.env.BACKUP_DIR || "/data/sauvegardes";
  mkdirSync(dir, {recursive:true});
  const path = dir + "/mon-reseau-idf-" + new Date().toISOString().replace(/[:.]/g, "-").slice(0, 19) + ".db";
  const db = new DatabaseSync(process.env.DATABASE_PATH);
  db.exec("PRAGMA busy_timeout=5000");
  db.prepare("VACUUM INTO ?").run(path);
  db.close();
  const copy = new DatabaseSync(path, {readOnly: true});
  if (copy.prepare("PRAGMA quick_check").get().quick_check !== "ok") process.exit(1);
  copy.close();
'
echo 'Sauvegarde SQLite vérifiée.'
mkdir "$stage/avant"
for file in app.js db.js pass.js pass-owner.js pairing.js; do
  [[ ! -e "src/$file" ]] || cp -p "src/$file" "$stage/avant/"
done
restart() {
  docker compose build api >/dev/null 2>&1 && docker compose up -d --no-deps api >/dev/null 2>&1
}
rollback() {
  echo 'Échec de la mise à jour, reprise de la version précédente.'
  cp -p "$stage"/avant/*.js src/
  restart
}
trap rollback ERR
install -m 644 "$stage"/src/*.js src/
restart
check_api() {
  api --input-type=module -e '
    const address = "http://localhost:8080";
    if ((await fetch(address+"/health")).status !== 200 ||
        (await fetch(address+"/v1/pass")).status !== 401 ||
        (await fetch(address+"/v1/pair", {method:"DELETE"})).status !== 401) process.exit(1);
  '
}
for attempt in {1..20}; do
  if check_api; then break; fi
  sleep 2
done
check_api
trap - ERR
echo 'API opérationnelle et authentification du Pass vérifiée.'
if [[ "$2" == true ]]; then
  result=$(api src/pass-owner.js --unique-recording-account) || {
    case "$result" in
      'Droits du propriétaire multiple'|'Droits du propriétaire none'|'Droits du propriétaire blocked'|'Droits du propriétaire unknown') echo "$result" ;;
      *) echo 'Désignation non confirmée.' ;;
    esac
    exit 2
  }
  case "$result" in
    'Droits du propriétaire assigned'|'Droits du propriétaire already') echo "$result" ;;
    *) exit 1 ;;
  esac
fi
