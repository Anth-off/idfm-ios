// L'app web est construite dans server/public : le serveur Hetzner la sert à la même adresse que son API.
// En développement (`npm run dev`), /api, /share et /s sont renvoyés vers le serveur local (port 8080).
import { svelte } from '@sveltejs/vite-plugin-svelte';
import { defineConfig } from 'vite';

const server = process.env.LIGNE_SERVER ?? 'http://127.0.0.1:8080';

export default defineConfig({
  plugins: [svelte()],
  build: {
    outDir: '../server/public',
    // server/public garde son .gitignore : scripts/clean-public.mjs le vide avant chaque construction.
    emptyOutDir: false,
    target: 'es2022',
    // MapLibre (le moteur de carte) pèse à lui seul ~1 Mo : il est chargé à part, en parallèle de l'app.
    chunkSizeWarningLimit: 1400,
    assetsInlineLimit: 0,
  },
  server: {
    proxy: {
      '/api': server,
      '/share': server,
      '/s/': server,
    },
  },
});
