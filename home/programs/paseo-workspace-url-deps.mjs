// importNpmLock rewrites the root package.json and each lock entry's `resolved`
// to a store path, but leaves workspace manifests untouched. npm still resolves
// a workspace dependency declared as a tarball URL by fetching that URL, and
// npmConfigHook runs offline. Rewrite those specs to the version the lock
// resolves so npm uses the store-backed lock entry instead. (The lock half of
// this rewrite lives in paseo-npm-lock.nix.)
//
// This is derived from package-lock.json rather than a static patch because
// upstream changes the URL (and version) with releases; a patch would need
// editing on every pin bump.
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const lock = JSON.parse(readFileSync('package-lock.json', 'utf8'));
const fields = ['dependencies', 'devDependencies', 'optionalDependencies', 'peerDependencies'];

for (const path of Object.keys(lock.packages ?? {})) {
  if (path === '' || path.includes('node_modules/')) continue;
  const file = join(path, 'package.json');
  if (!existsSync(file)) continue;

  const manifest = JSON.parse(readFileSync(file, 'utf8'));
  let changed = false;
  for (const field of fields) {
    for (const [name, spec] of Object.entries(manifest[field] ?? {})) {
      if (typeof spec !== 'string' || !/^https?:\/\//.test(spec)) continue;
      const resolved = lock.packages?.[`node_modules/${name}`]?.version;
      if (!resolved) continue;
      manifest[field][name] = resolved;
      changed = true;
    }
  }
  if (changed) writeFileSync(file, `${JSON.stringify(manifest, null, 2)}\n`);
}
