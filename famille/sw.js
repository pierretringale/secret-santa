// [TIRAGE-SW] — Noël de la famille : garde une copie de la page sur le téléphone pour la rouvrir sans réseau
// Trigger    : enregistré par app.js à la première visite
// Étapes     : installation → copie des fichiers du site ; ensuite réseau d'abord, copie en secours
// Contraintes: ne touche qu'aux fichiers du site (jamais aux appels Supabase, d'une autre origine)
// Cas limites: voir README.md section « Limites »

// Même origine que le Noël des Darons : on ne touche qu'aux copies préfixées noel-famille-.
const PREFIXE = "noel-famille-";
const CACHE = PREFIXE + "v1";
const FICHIERS = [
  "./",
  "index.html",
  "style.css",
  "app.js",
  "assets/vignette.jpg",
  "assets/aura.jpg",
  "assets/fonts/fraunces-latin-400-italic.woff2",
  "assets/fonts/fraunces-latin-600-italic.woff2",
  "assets/fonts/manrope-latin-400-normal.woff2",
  "assets/fonts/manrope-latin-500-normal.woff2",
  "assets/fonts/manrope-latin-600-normal.woff2",
  "assets/fonts/manrope-latin-700-normal.woff2",
  "assets/fonts/manrope-latin-800-normal.woff2",
];

// === ÉTAPE 1 : INSTALLATION, COPIE DES FICHIERS ===
self.addEventListener("install", (evenement) => {
  evenement.waitUntil(caches.open(CACHE).then((cache) => cache.addAll(FICHIERS)));
  self.skipWaiting();
});

// === ÉTAPE 2 : ACTIVATION, SUPPRESSION DES ANCIENNES COPIES ===
self.addEventListener("activate", (evenement) => {
  evenement.waitUntil(
    caches
      .keys()
      .then((cles) => Promise.all(cles.filter((cle) => cle.startsWith(PREFIXE) && cle !== CACHE).map((cle) => caches.delete(cle))))
      .then(() => self.clients.claim())
  );
});

// === ÉTAPE 3 : RÉSEAU D'ABORD, COPIE SI LE RÉSEAU NE RÉPOND PAS ===
self.addEventListener("fetch", (evenement) => {
  const requete = evenement.request;
  if (requete.method !== "GET" || new URL(requete.url).origin !== self.location.origin) return;

  evenement.respondWith(
    fetch(requete)
      .then((reponseReseau) => {
        if (reponseReseau.ok) {
          const copie = reponseReseau.clone();
          caches.open(CACHE).then((cache) => cache.put(requete, copie));
        }
        return reponseReseau;
      })
      .catch(() => caches.match(requete, { ignoreSearch: true }))
  );
});
