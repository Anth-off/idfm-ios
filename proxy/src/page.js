// Page web publique d'un trajet partagé : lisible sur n'importe quel téléphone.
// Dans la langue de l'app de celui qui partage (champ « language » du trajet) : ce qui vient de l'app (étape en cours,
// prochain arrêt, avertissement) est déjà dans cette langue. Page introuvable : la langue du navigateur.

// {0} : la valeur insérée.
const TEXTS = {
  fr: {
    arrivedAt: "Arrivé à {0}", onTheWay: "En route vers {0}", destination: "destination",
    expected: "Arrivée prévue à {0}. Suivez le trajet en direct.", follow: "Suivez le trajet en direct.",
    eyebrow: "Mon Réseau IDF · trajet partagé", live: "En direct", arrival: "Arrivée", expectedArrival: "Arrivée prévue",
    rightNow: "En ce moment", map: "Carte du trajet", steps: "Étapes",
    footer: "Position estimée d'après les horaires en temps réel quand le GPS ne capte pas. Données : Île-de-France Mobilités.",
    unavailable: "Trajet indisponible", gone: "Ce trajet n'est plus partagé, ou le lien est incomplet.",
    disabled: "Le partage de trajet n'est pas encore activé sur ce relais.",
    justNow: "à l'instant", minAgo: "il y a {0} min", hoursAgo: "il y a {0} h", arrived: "Arrivé", ended: "Partage terminé",
    noNews: "Pas de nouvelles {0}", from: "depuis {0}", shared: "Trajet partagé", demo: " · démo", finished: "Terminé",
    imminent: "Imminent", inMinutes: "dans {0} min", late: "+{0} min de retard", onTime: "À l'heure", walk: "À pied",
    walkTo: "À pied jusqu'à {0}", notShared: "Ce trajet n'est plus partagé.", updated: "Mis à jour {0}",
  },
  en: {
    arrivedAt: "Arrived at {0}", onTheWay: "On the way to {0}", destination: "destination",
    expected: "Expected arrival at {0}. Follow the trip live.", follow: "Follow the trip live.",
    eyebrow: "Mon Réseau IDF · shared trip", live: "Live", arrival: "Arrival", expectedArrival: "Expected arrival",
    rightNow: "Right now", map: "Trip map", steps: "Steps",
    footer: "Position estimated from real-time timetables when GPS has no signal. Data: Île-de-France Mobilités.",
    unavailable: "Trip unavailable", gone: "This trip is no longer shared, or the link is incomplete.",
    disabled: "Trip sharing is not enabled on this relay yet.",
    justNow: "just now", minAgo: "{0} min ago", hoursAgo: "{0} h ago", arrived: "Arrived", ended: "Sharing ended",
    noNews: "Last update {0}", from: "from {0}", shared: "Shared trip", demo: " · demo", finished: "Finished",
    imminent: "Any moment", inMinutes: "in {0} min", late: "+{0} min late", onTime: "On time", walk: "On foot",
    walkTo: "Walk to {0}", notShared: "This trip is no longer shared.", updated: "Updated {0}",
  },
  es: {
    arrivedAt: "Ha llegado a {0}", onTheWay: "De camino a {0}", destination: "destino",
    expected: "Llegada prevista a las {0}. Sigue el trayecto en directo.", follow: "Sigue el trayecto en directo.",
    eyebrow: "Mon Réseau IDF · trayecto compartido", live: "En directo", arrival: "Llegada", expectedArrival: "Llegada prevista",
    rightNow: "Ahora mismo", map: "Mapa del trayecto", steps: "Etapas",
    footer: "Posición estimada a partir de los horarios en tiempo real cuando el GPS no tiene señal. Datos: Île-de-France Mobilités.",
    unavailable: "Trayecto no disponible", gone: "Este trayecto ya no se comparte o el enlace está incompleto.",
    disabled: "Compartir trayectos aún no está activado en este relé.",
    justNow: "justo ahora", minAgo: "hace {0} min", hoursAgo: "hace {0} h", arrived: "Ha llegado", ended: "Ya no se comparte",
    noNews: "Última noticia {0}", from: "desde {0}", shared: "Trayecto compartido", demo: " · demo", finished: "Terminado",
    imminent: "Inminente", inMinutes: "en {0} min", late: "+{0} min de retraso", onTime: "Puntual", walk: "A pie",
    walkTo: "A pie hasta {0}", notShared: "Este trayecto ya no se comparte.", updated: "Actualizado {0}",
  },
  de: {
    arrivedAt: "Angekommen in {0}", onTheWay: "Unterwegs nach {0}", destination: "Ziel",
    expected: "Voraussichtliche Ankunft um {0}. Verfolge die Fahrt live.", follow: "Verfolge die Fahrt live.",
    eyebrow: "Mon Réseau IDF · geteilte Fahrt", live: "Live", arrival: "Ankunft", expectedArrival: "Voraussichtliche Ankunft",
    rightNow: "Gerade", map: "Karte der Fahrt", steps: "Etappen",
    footer: "Position anhand der Echtzeit-Fahrpläne geschätzt, wenn das GPS keinen Empfang hat. Daten: Île-de-France Mobilités.",
    unavailable: "Fahrt nicht verfügbar", gone: "Diese Fahrt wird nicht mehr geteilt oder der Link ist unvollständig.",
    disabled: "Das Teilen von Fahrten ist auf diesem Relay noch nicht aktiviert.",
    justNow: "gerade eben", minAgo: "vor {0} Min.", hoursAgo: "vor {0} Std.", arrived: "Angekommen", ended: "Teilen beendet",
    noNews: "Letzte Meldung {0}", from: "ab {0}", shared: "Geteilte Fahrt", demo: " · Demo", finished: "Beendet",
    imminent: "Gleich", inMinutes: "in {0} Min.", late: "+{0} Min. Verspätung", onTime: "Pünktlich", walk: "Zu Fuß",
    walkTo: "Zu Fuß nach {0}", notShared: "Diese Fahrt wird nicht mehr geteilt.", updated: "Aktualisiert {0}",
  },
  it: {
    arrivedAt: "Arrivato a {0}", onTheWay: "In viaggio verso {0}", destination: "destinazione",
    expected: "Arrivo previsto alle {0}. Segui il viaggio in diretta.", follow: "Segui il viaggio in diretta.",
    eyebrow: "Mon Réseau IDF · viaggio condiviso", live: "In diretta", arrival: "Arrivo", expectedArrival: "Arrivo previsto",
    rightNow: "In questo momento", map: "Mappa del viaggio", steps: "Tappe",
    footer: "Posizione stimata in base agli orari in tempo reale quando il GPS non ha segnale. Dati: Île-de-France Mobilités.",
    unavailable: "Viaggio non disponibile", gone: "Questo viaggio non è più condiviso o il link è incompleto.",
    disabled: "La condivisione dei viaggi non è ancora attiva su questo relay.",
    justNow: "proprio ora", minAgo: "{0} min fa", hoursAgo: "{0} h fa", arrived: "Arrivato", ended: "Condivisione terminata",
    noNews: "Ultimo aggiornamento {0}", from: "da {0}", shared: "Viaggio condiviso", demo: " · demo", finished: "Terminato",
    imminent: "Imminente", inMinutes: "tra {0} min", late: "+{0} min di ritardo", onTime: "In orario", walk: "A piedi",
    walkTo: "A piedi fino a {0}", notShared: "Questo viaggio non è più condiviso.", updated: "Aggiornato {0}",
  },
};

export const LANGUAGES = Object.keys(TEXTS);

/** « de », « de-DE », « en_GB »… ; le français pour une langue que la page ne parle pas. */
export function pageLanguage(value) {
  const code = String(value ?? "").trim().toLowerCase().slice(0, 2);
  return Object.hasOwn(TEXTS, code) ? code : "fr";
}

/** La première langue du navigateur (en-tête Accept-Language) que la page parle ; le français sinon. */
export function browserLanguage(header) {
  for (const part of String(header ?? "").split(",")) {
    const code = part.trim().toLowerCase().slice(0, 2);
    if (Object.hasOwn(TEXTS, code)) return code;
  }
  return "fr";
}

const fill = (text, value) => text.replace("{0}", value);

function escapeHTML(value) {
  return String(value ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

// JSON sûr à placer dans une balise <script>.
function inlineJSON(value) {
  return JSON.stringify(value).replace(/</g, "\\u003c").replace(/>/g, "\\u003e").replace(/&/g, "\\u0026")
    .replace(/\u2028/g, "\\u2028").replace(/\u2029/g, "\\u2029");
}

const STYLE = `
:root{--bg:#0E1116;--surface:#171B23;--raised:#1F2430;--track:#2A303C;--divider:#262C37;--text:#F2F4F7;--soft:#C9D0DA;--muted:#A3ACB9;--faint:#7C8594;--live:#3DDC97;--liveBg:#13261F;--warn:#FFB547;--warnBg:#2A2113;--pos:#2F6BFF;color-scheme:dark}
*{box-sizing:border-box}
html,body{margin:0;background:var(--bg);color:var(--text);font:15px/1.4 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,"Helvetica Neue",Arial,sans-serif;-webkit-font-smoothing:antialiased}
.wrap{max-width:560px;margin:0 auto;padding:20px max(16px,env(safe-area-inset-left)) 32px max(16px,env(safe-area-inset-right));display:flex;flex-direction:column;gap:16px}
.eyebrow{font-size:11px;font-weight:600;letter-spacing:.14em;text-transform:uppercase;color:var(--muted)}
.top{display:flex;justify-content:space-between;align-items:center;gap:12px}
.pill{display:inline-flex;align-items:center;gap:8px;padding:6px 11px;border-radius:999px;font-size:12px;font-weight:600;background:var(--liveBg);color:var(--live)}
.pill.warn{background:var(--warnBg);color:var(--warn)}
.pill.off{background:var(--raised);color:var(--muted)}
.dot{position:relative;width:8px;height:8px}
.dot::before,.dot::after{content:"";position:absolute;inset:0;border-radius:50%;background:currentColor}
.dot::before{animation:ping 1.8s cubic-bezier(.2,.6,.3,1) infinite}
@keyframes ping{0%{transform:scale(.6);opacity:.9}100%{transform:scale(2.6);opacity:0}}
h1{margin:0;font-family:"Arial Narrow","Roboto Condensed","Helvetica Neue",sans-serif;font-stretch:condensed;font-weight:800;font-size:38px;line-height:1;letter-spacing:-.01em;text-wrap:balance}
.eta{display:flex;align-items:flex-end;justify-content:space-between;gap:12px}
.eta .time{font-family:"Arial Narrow","Roboto Condensed",sans-serif;font-stretch:condensed;font-weight:800;font-size:52px;line-height:.9;font-variant-numeric:tabular-nums}
.eta .sub{color:var(--muted);font-size:13px;margin-top:4px}
.eta .right{text-align:right}
.eta .left-min{font-size:20px;font-weight:700;font-variant-numeric:tabular-nums}
.delay{font-size:12px;font-weight:600;color:var(--warn)}
.ontime{font-size:12px;font-weight:600;color:var(--live)}
.card{background:var(--surface);border-radius:22px;padding:16px;display:flex;flex-direction:column;gap:14px}
.now{display:flex;align-items:center;gap:14px}
.big{display:flex;align-items:baseline;gap:4px;flex:none}
.big b{font-family:"Arial Narrow","Roboto Condensed",sans-serif;font-stretch:condensed;font-weight:800;font-size:56px;line-height:.85;font-variant-numeric:tabular-nums}
.big span{color:var(--muted);font-size:13px;font-weight:600}
.what{min-width:0;display:flex;flex-direction:column;gap:4px}
.what .cap{color:var(--muted);font-size:12px}
.what .head{font-size:19px;font-weight:700;line-height:1.15}
.badge{display:inline-flex;align-items:center;justify-content:center;min-width:24px;height:24px;padding:0 4px;border-radius:7px;font-weight:800;font-size:12px;font-family:"Arial Narrow",sans-serif}
.badge.round{border-radius:50%}
.bar{height:6px;border-radius:3px;background:var(--track);overflow:hidden}
.bar i{display:block;height:100%;width:0;border-radius:3px;background:var(--text);transition:width .8s ease}
.next{display:flex;align-items:center;gap:10px;color:var(--soft);font-size:14px}
#map{height:300px;border-radius:22px;overflow:hidden;background:var(--surface)}
.legs{list-style:none;margin:0;padding:0;display:flex;flex-direction:column}
.legs li{display:grid;grid-template-columns:28px 1fr auto;align-items:center;gap:12px;padding:9px 0;border-bottom:1px solid var(--divider)}
.legs li:last-child{border-bottom:0}
.legs .t{color:var(--muted);font-variant-numeric:tabular-nums;font-size:13px}
.legs .w{color:var(--faint);text-align:center}
.legs .done{opacity:.45}
.banner{padding:12px 14px;border-radius:16px;font-size:14px}
.banner.warn{background:var(--warnBg);color:#F5DDB6}
.banner.ok{background:var(--liveBg);color:var(--live)}
footer{color:var(--faint);font-size:12px;display:flex;flex-direction:column;gap:4px}
.puck{width:20px;height:20px;border-radius:50%;background:var(--pos);border:4px solid var(--text);box-shadow:0 2px 10px rgba(0,0,0,.6)}
.leaflet-container{background:#0E1116!important}
.leaflet-tile-pane{filter:invert(100%) hue-rotate(180deg) brightness(.85) contrast(.9) saturate(.25)}
.leaflet-control-attribution{background:rgba(14,17,22,.7)!important;color:var(--faint)!important}
.leaflet-control-attribution a{color:var(--muted)!important}
@media (prefers-reduced-motion:reduce){.dot::before{animation:none}.bar i{transition:none}}
`;

const SCRIPT = `
(function(){
  var data = JSON.parse(document.getElementById("initial").textContent);
  var id = data.id, snap = data.snapshot, updatedAt = data.updatedAt, T = data.t;
  var f = function(text, value){ return text.replace("{0}", value); };
  var $ = function(s){ return document.querySelector(s); };
  var map, routeLayer, puck, fitted = false;

  function minutesUntil(iso){ return Math.round((Date.parse(iso) - Date.now()) / 60000); }
  function badge(line){
    if (!line) return null;
    var b = document.createElement("span");
    b.className = "badge" + (line.round ? " round" : "");
    b.style.background = "#" + line.color; b.style.color = "#" + line.textColor;
    b.textContent = line.code;
    return b;
  }
  function hhmm(iso){
    if (!iso) return "";
    return new Date(iso).toLocaleTimeString("fr-FR", {hour: "numeric", minute: "2-digit", timeZone: "Europe/Paris"}).replace(":", ":");
  }
  function ago(iso){
    var s = Math.max(0, Math.round((Date.now() - Date.parse(iso)) / 1000));
    if (s < 60) return T.justNow;
    var m = Math.round(s / 60);
    return m < 60 ? f(T.minAgo, m) : f(T.hoursAgo, Math.round(m / 60));
  }

  function render(){
    var stale = updatedAt && (Date.now() - Date.parse(updatedAt) > 4 * 60000);
    var pill = $("#pill");
    if (snap.status === "arrived") { pill.className = "pill"; pill.textContent = T.arrived; }
    else if (snap.status === "stopped") { pill.className = "pill off"; pill.textContent = T.ended; }
    else if (stale) { pill.className = "pill warn"; pill.textContent = f(T.noNews, ago(updatedAt)); }
    else { pill.className = "pill"; pill.innerHTML = '<span class="dot"></span>'; pill.appendChild(document.createTextNode(T.live)); }

    $("#title").textContent = f(snap.status === "arrived" ? T.arrivedAt : T.onTheWay, snap.destination);
    $("#who").textContent = (snap.sender ? snap.sender + " · " : "") + (snap.origin ? f(T.from, snap.origin) : T.shared) + (snap.demo ? T.demo : "");
    $("#time").textContent = snap.arrivalText || hhmm(snap.arrival);
    var left = snap.arrival ? minutesUntil(snap.arrival) : null;
    $("#left").textContent = snap.status === "arrived" ? T.finished : (left === null ? "" : left <= 0 ? T.imminent : f(T.inMinutes, left));
    var delay = $("#delay");
    if (snap.delayMinutes && snap.delayMinutes >= 2) { delay.className = "delay"; delay.textContent = f(T.late, Math.round(snap.delayMinutes)); }
    else if (snap.status === "active") { delay.className = "ontime"; delay.textContent = T.onTime; }
    else { delay.textContent = ""; }

    var showNow = snap.status === "active" && (snap.headline || snap.caption);
    $("#nowcard").hidden = !showNow;
    if (showNow) {
      $("#bigv").textContent = snap.bigValue || "";
      $("#bigu").textContent = snap.bigUnit || "";
      $("#cap").textContent = snap.caption || "";
      $("#head").textContent = snap.headline || "";
      var holder = $("#linebadge"); holder.innerHTML = "";
      var b = badge(snap.line); if (b) holder.appendChild(b);
      $("#bar").style.width = Math.round((snap.progress || 0) * 100) + "%";
      $("#next").textContent = snap.next || "";
      $("#next").hidden = !snap.next;
    }
    var notice = $("#notice");
    notice.hidden = !snap.notice;
    notice.textContent = snap.notice || "";

    renderLegs();
    renderMap();
    $("#updated").textContent = f(T.updated, ago(updatedAt));
  }

  function renderLegs(){
    var list = $("#legs"); list.innerHTML = "";
    (snap.legs || []).forEach(function(leg){
      if (leg.kind === "wait") return;
      var li = document.createElement("li");
      if (leg.arrival && Date.parse(leg.arrival) < Date.now() && snap.status === "active") li.className = "done";
      var icon = document.createElement("span");
      var b = badge(leg.line);
      if (b) icon.appendChild(b); else { icon.className = "w"; icon.textContent = "🚶"; icon.setAttribute("aria-label", T.walk); }
      var text = document.createElement("span");
      text.textContent = leg.line ? (leg.from || "") + " → " + (leg.to || "") : f(T.walkTo, leg.to || T.destination);
      var t = document.createElement("span"); t.className = "t"; t.textContent = hhmm(leg.departure);
      li.appendChild(icon); li.appendChild(text); li.appendChild(t);
      list.appendChild(li);
    });
    $("#legscard").hidden = !list.children.length;
  }

  function renderMap(){
    if (typeof L === "undefined") { $("#map").hidden = true; return; }
    if (!map) {
      map = L.map("map", {zoomControl: false, attributionControl: true});
      L.tileLayer("https://tile.openstreetmap.org/{z}/{x}/{y}.png", {
        maxZoom: 19,
        attribution: '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a>'
      }).addTo(map);
      routeLayer = L.layerGroup().addTo(map);
    }
    routeLayer.clearLayers();
    var bounds = [];
    (snap.legs || []).forEach(function(leg){
      if (!leg.path || leg.path.length < 2) return;
      var color = leg.line ? "#" + leg.line.color : "#8A93A3";
      if (leg.line) L.polyline(leg.path, {color: color, weight: 14, opacity: .22}).addTo(routeLayer);
      L.polyline(leg.path, leg.line ? {color: color, weight: 6, opacity: 1} : {color: color, weight: 4, dashArray: "1 8", lineCap: "round"}).addTo(routeLayer);
      bounds = bounds.concat(leg.path);
    });
    if (snap.position) {
      var ll = [snap.position.lat, snap.position.lon];
      if (!puck) puck = L.marker(ll, {icon: L.divIcon({className: "", html: '<div class="puck"></div>', iconSize: [20, 20], iconAnchor: [10, 10]})}).addTo(map);
      else puck.setLatLng(ll);
      if (snap.status === "active") map.setView(ll, fitted ? map.getZoom() : 14, {animate: fitted});
      fitted = true;
    }
    if (!fitted && bounds.length) { map.fitBounds(bounds, {padding: [24, 24]}); fitted = true; }
  }

  function poll(){
    fetch("/share/" + id + ".json", {cache: "no-store"}).then(function(r){
      if (r.status === 404) { snap.status = "stopped"; snap.notice = T.notShared; return null; }
      return r.ok ? r.json() : null;
    }).then(function(body){
      if (body) { snap = body.snapshot; updatedAt = body.updatedAt; }
      render();
    }).catch(function(){ render(); });
  }

  render();
  setInterval(function(){ if (snap.status === "active") poll(); else render(); }, 15000);
  document.addEventListener("visibilitychange", function(){ if (!document.hidden && snap.status === "active") poll(); });
})();
`;

export function renderPage({ id, snapshot, updatedAt }) {
  const lang = pageLanguage(snapshot.language);
  const t = TEXTS[lang];
  const destination = snapshot.destination ?? t.destination;
  const title = fill(snapshot.status === "arrived" ? t.arrivedAt : t.onTheWay, destination);
  const description = snapshot.arrivalText ? fill(t.expected, snapshot.arrivalText) : t.follow;
  return `<!doctype html>
<html lang="${lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="robots" content="noindex,nofollow">
<meta name="theme-color" content="#0E1116">
<title>${escapeHTML(title)}</title>
<meta property="og:title" content="${escapeHTML(title)}">
<meta property="og:description" content="${escapeHTML(description)}">
<meta property="og:type" content="website">
<link rel="stylesheet" href="https://cdnjs.cloudflare.com/ajax/libs/leaflet/1.9.4/leaflet.min.css">
<style>${STYLE}</style>
</head>
<body>
<main class="wrap">
  <div class="top"><span class="eyebrow">${escapeHTML(t.eyebrow)}</span><span id="pill" class="pill"><span class="dot"></span>${escapeHTML(t.live)}</span></div>
  <div><h1 id="title">${escapeHTML(title)}</h1><div id="who" class="eta sub" style="display:block;margin-top:6px"></div></div>
  <section class="eta" aria-label="${escapeHTML(t.arrival)}">
    <div><div id="time" class="time">${escapeHTML(snapshot.arrivalText ?? "")}</div><div class="sub">${escapeHTML(t.expectedArrival)}</div></div>
    <div class="right"><div id="left" class="left-min"></div><div id="delay"></div></div>
  </section>
  <section id="nowcard" class="card" aria-label="${escapeHTML(t.rightNow)}">
    <div class="now">
      <div class="big"><b id="bigv"></b><span id="bigu"></span></div>
      <div class="what"><span id="cap" class="cap"></span><span id="head" class="head"></span><span id="linebadge"></span></div>
    </div>
    <div class="bar"><i id="bar"></i></div>
    <div id="next" class="next"></div>
  </section>
  <div id="notice" class="banner warn" hidden></div>
  <div id="map" role="img" aria-label="${escapeHTML(t.map)}"></div>
  <section id="legscard" class="card" aria-label="${escapeHTML(t.steps)}"><ul id="legs" class="legs"></ul></section>
  <footer><span id="updated"></span><span>${escapeHTML(t.footer)}</span></footer>
</main>
<script id="initial" type="application/json">${inlineJSON({ id, snapshot, updatedAt, t })}</script>
<script src="https://cdnjs.cloudflare.com/ajax/libs/leaflet/1.9.4/leaflet.min.js"></script>
<script>${SCRIPT}</script>
</body>
</html>`;
}

/** `reason` : « gone » (plus partagé, lien incomplet) ou « disabled » (partage pas activé sur ce relais). */
export function renderMissingPage(reason, language = "fr") {
  const lang = pageLanguage(language);
  const t = TEXTS[lang];
  const message = t[reason === "disabled" ? "disabled" : "gone"];
  return `<!doctype html>
<html lang="${lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex,nofollow">
<title>${escapeHTML(t.unavailable)}</title>
<style>${STYLE}</style>
</head>
<body>
<main class="wrap">
  <span class="eyebrow">${escapeHTML(t.eyebrow)}</span>
  <h1>${escapeHTML(t.unavailable)}</h1>
  <p style="color:var(--soft)">${escapeHTML(message)}</p>
</main>
</body>
</html>`;
}
