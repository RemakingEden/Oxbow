import assert from 'node:assert/strict';
import test from 'node:test';
import { checkPullRequestRoute, scopesForFiles } from './ci-scope.mjs';

test('docs do not start build jobs', () => {
  assert.deepEqual(scopesForFiles(['AGENTS.md', 'app/README.md']), {
    web: false, backend: false, stabilisation: false, android: false,
  });
});

test('change detector edits run only the required changes job', () => {
  assert.deepEqual(scopesForFiles(['scripts/ci-scope.mjs']), {
    web: false, backend: false, stabilisation: false, android: false,
  });
});

test('deployment wiring changes run only the required changes job', () => {
  assert.deepEqual(scopesForFiles([
    '.github/workflows/pages.yaml',
    'scripts/publish-web-preview',
  ]), {
    web: false, backend: false, stabilisation: false, android: false,
  });
});

test('web changes run only web checks', () => {
  assert.deepEqual(scopesForFiles(['web/app.mjs']), {
    web: true, backend: false, stabilisation: false, android: false,
  });
});

test('stabilisation changes run backend and Python checks', () => {
  assert.deepEqual(scopesForFiles(['backend/stabilisation/align.py']), {
    web: false, backend: true, stabilisation: true, android: false,
  });
});

test('API and CI changes check all consumers', () => {
  assert.deepEqual(scopesForFiles(['api/openapi.yaml']), {
    web: true, backend: true, stabilisation: true, android: true,
  });
  assert.deepEqual(scopesForFiles(['.github/workflows/ci.yaml']), {
    web: true, backend: true, stabilisation: true, android: true,
  });
});

test('main accepts releases and named hotfixes only', () => {
  for (const head of ['development', 'hotfix/android-release-verification']) {
    assert.doesNotThrow(() => checkPullRequestRoute('main', head));
  }
  for (const head of ['feature/upload', 'fix/release', 'docs/readme', 'hotfix', 'hotfix/', 'hotfix-quick']) {
    assert.throws(() => checkPullRequestRoute('main', head), /development or hotfix/);
  }
});

test('ordinary changes and release syncs can still target development', () => {
  for (const head of ['feature/upload', 'fix/upload', 'docs/readme', 'main', 'sync/main-history']) {
    assert.doesNotThrow(() => checkPullRequestRoute('development', head));
  }
});
