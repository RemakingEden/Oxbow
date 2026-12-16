import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

export function scopesForFiles(files) {
  const scopes = { web: false, backend: false, stabilisation: false, android: false };
  const all = () => {
    for (const key of Object.keys(scopes)) scopes[key] = true;
  };
  for (const file of files) {
    if (file.endsWith('.md')) continue;
    if (file.startsWith('scripts/ci-scope.')) continue;
    // Deleted paths still appear in the PR diff; the removed preview helper belongs to web.
    if (file === '.github/workflows/pages.yaml' || file === 'scripts/publish-web-preview') {
      scopes.web = true;
    } else if (file === '.github/workflows/android-release.yaml') {
      scopes.android = true;
    } else if (file.startsWith('.github/workflows/') || file.startsWith('api/')) {
      all();
    } else if (file.startsWith('app/')) {
      scopes.android = true;
    } else if (file.startsWith('web/')) {
      scopes.web = true;
    } else if (file.startsWith('backend/')) {
      scopes.backend = true;
      if (file.startsWith('backend/stabilisation/') || file === 'backend/Worker.Dockerfile') {
        scopes.stabilisation = true;
      }
    } else if (file.startsWith('scripts/')) {
      scopes.backend = true;
      scopes.stabilisation = true;
      if (file === 'scripts/build-feature-apk' || file === 'scripts/check-phone-apk-update') {
        scopes.android = true;
      }
    } else if (file.startsWith('config/') || file === 'compose.yaml' || file === 'render.yaml') {
      scopes.backend = true;
      scopes.stabilisation = true;
    } else {
      all();
    }
  }
  return scopes;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const files = readFileSync(0, 'utf8').split('\0').filter(Boolean);
  for (const [key, enabled] of Object.entries(scopesForFiles(files))) {
    process.stdout.write(`${key}=${enabled}\n`);
  }
}
