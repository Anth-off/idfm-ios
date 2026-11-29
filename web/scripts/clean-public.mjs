// Vide server/public avant une nouvelle construction, sauf son .gitignore (le site construit n'est pas versionné).
import { readdirSync, rmSync } from 'node:fs';

const dir = new URL('../../server/public/', import.meta.url);
for (const name of readdirSync(dir)) {
  if (name !== '.gitignore') rmSync(new URL(name, dir), { recursive: true, force: true });
}
