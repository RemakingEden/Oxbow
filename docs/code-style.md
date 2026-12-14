# Code style and contributor guide

This is the default standard for changes to this repository. It applies to human
contributors and coding agents. Its purpose is to make a change understandable
without knowing the history of the project. Prefer a small, clear implementation
over a clever or highly abstract one. Review existing code against these rules
when touching it; unrelated legacy code does not need to be renamed in the same
change.

## What is in this repository

| Area | Language and responsibility | Start here |
| --- | --- | --- |
| `app/lib/` | Dart and Flutter: mobile UI, device access, local persistence, API clients | `app/lib/main.dart` |
| `backend/src/` | TypeScript on Node.js 24: Fastify API, PostgreSQL, photo storage, maintenance | `backend/src/app.ts`, `backend/src/server.ts` |
| `api/openapi.yaml` | Versioned HTTP contract between the two independently deployed parts | API paths and schemas |
| `backend/migrations/` | Ordered PostgreSQL schema changes | Existing migrations |
| `app/test/`, `app/integration_test/`, `backend/src/**/*.test.ts` | Behavior and persistence checks | Nearest relevant test |

The backend is **TypeScript**, compiled to JavaScript for Node. The mobile app is
**Dart**, not JavaScript or TypeScript. Native platform glue also contains Kotlin,
Swift, and build configuration; follow each platform's formatter and established
conventions there.

## Principles for every change

1. **Make intent visible.** Name things for their domain meaning and units. Keep
   functions focused, put related code together, and make state transitions
   explicit. Do not shorten names to save characters or for imagined runtime
   performance.
2. **Keep one source of truth for each fact.** Reuse a helper when two places
   implement the same rule. Keep distinct behavior separate even if its code
   happens to look alike. Avoid building a framework to remove a few lines of
   harmless repetition.
3. **Put policy at the owning boundary.** UI renders and sends actions; services
   and repositories own decisions and data; API handlers parse and translate
   requests; storage code owns persistence. Validate external data before it
   enters trusted code.
4. **Preserve data and contracts.** Captured originals, stable identifiers,
   upload receipts, installation identity, and backup integrity have explicit
   invariants. A refactor must preserve those invariants and test the relevant
   failure and retry paths.
5. **Use the language and tooling already here.** Follow Dart and TypeScript
   idioms. Run formatters; do not hand-format against them. Add dependencies or
   architectural layers only when they solve a demonstrated problem.

## Names, files, and readable code

- Use full, searchable names: `observationId`, `capturePosition`,
  `administratorSecret`, `receivedAt`, `accuracyMetres`. Prefer `position` over
  `p`, `row` only within a small database mapping, and `error` over `e`.
  Familiar domain acronyms such as `HTTP`, `GPS`, `URL`, `UUID`, and `SHA256` are
  acceptable. Name booleans as questions or states, such as `isUploading` or
  `canCreateSpot`.
- Include units when a value can be misunderstood: `timeoutMilliseconds`,
  `maxImageBytes`, `accuracyMetres`, `timezoneOffsetMinutes`. Name collections
  in the plural. Use verbs for operations, nouns for values, and `try...` or
  `parse...` when failure is an expected result.
- Keep existing file naming conventions: `snake_case.dart` in Flutter and the
  existing `snake_case.ts` in the backend. TypeScript uses `camelCase` for
  variables/functions and `PascalCase` for types/classes. Dart uses
  `lowerCamelCase` for variables/members, `UpperCamelCase` for types, and a
  leading underscore for library-private members. Environment variables use
  `SCREAMING_SNAKE_CASE`. Do not rename all backend files to the reference
  guide's kebab case merely for consistency with an external example.
- Prefer one declaration per line when values have different meanings. Avoid
  chained ternaries, compressed control flow, and unrelated work in one method.
  Use early returns when they reduce nesting. Braces are preferred when a
  branch has more than a trivial single statement.
- Do not introduce arbitrary file-length limits. Split a file when it has
  separate responsibilities or a reader must hold several workflows in mind at
  once. Give extracted units names that explain their role; avoid a generic
  `utils` or `helpers` dumping ground.
- Do not optimize names, abstractions, allocations, or control flow on a
  performance hunch. Measure first, document the measured constraint, and
  retain readable names in optimized code.

```typescript
const maxImageBytes = 25 * 1024 * 1024;
const uploadTimeoutMilliseconds = 60_000;

function isWithinImageLimit(imageLengthBytes: number): boolean {
  return imageLengthBytes <= maxImageBytes;
}
```

The example values are illustrative. In production, put a shared rule in the
appropriate named contract/configuration module rather than copying it.

## Constants, duplication, and comments

- Give non-obvious domain values a name close to their owner: upload limits,
  page sizes, GPS freshness and accuracy, retry deadlines, cache versions, and
  UI layout breakpoints. Include the unit. Keep contract values synchronized
  with `api/openapi.yaml` and tests. Values that are self-evident in context
  (`0`, `1`, a single list index, or a standard HTTP status) need no constant.
- Do not duplicate parsing, validation, or state-transition rules. Extract a
  helper when it expresses a shared concept, and keep it in the feature that
  owns that concept. When Dart and TypeScript must enforce the same wire
  contract, each language needs its own implementation plus matching contract
  tests; they cannot share source code directly.
- Write code that explains *what* happens. Comments should explain a necessary
  *why*: a safety invariant, external protocol quirk, platform limitation,
  migration constraint, or non-obvious recovery ordering. Put operational
  procedures in docs. Delete comments that repeat the next line or compensate
  for an unclear name. Public API documentation is useful when callers cannot
  infer the contract from types and names.
- Do not silently swallow failures. An empty `catch` is acceptable only when
  the failure is explicitly safe to ignore, with a nearby explanation of why
  and a test when the path protects data. Otherwise return a typed failure,
  surface a user action, log with safe context, or rethrow.

## Flutter and Dart

- Organize by feature (`captures`, `spots`, `projects`, `access`, `map`). Keep
  widgets responsible for layout, simple visibility and navigation. Put
  capture rules, validation, persistence, network calls and state changes in
  controllers/services/repositories. A screen should be readable as a UI flow.
- Follow one-way data flow: user action → controller/service/repository → new
  state → widget rebuild. Use `ChangeNotifier`/`Listenable` where it already
  fits. Inject dependencies through constructors or feature factories rather
  than reaching into globals from business logic. Add an abstract dependency
  when a real alternate implementation or test fake needs it, not by default
  for every class.
- Prefer immutable domain and transport values with `final` fields and
  explicit constructors. Parse `Map<String, dynamic>` at the JSON/SQLite
  boundary, validate required fields, then pass typed values inward. Avoid
  force unwraps and `late` when a constructor, nullable branch, or explicit
  state type can prove the value exists.
- Await asynchronous work that affects correctness. For deliberately detached
  UI work, use `unawaited` only when the called operation handles its own
  error and lifecycle. Check `mounted` after awaits before touching widget
  state. Dispose controllers, subscriptions, clients, timers, and notifiers.
  Make camera and location permissions and unavailable states visible to users.
- Keep persistent local capture facts separate from mutable display
  preferences, upload status and remote read caches. Saving an original must
  finish its durable steps before reporting success. A retry must keep the
  same IDs and bytes. Do not allow a cache refresh or a project edit to retarget
  an existing capture.
- Use `dart format` and `flutter analyze`; add focused unit/widget tests for
  domain logic and visible states. Use device integration tests for native
  camera, filesystem, SQLite and lifecycle behavior that mocks cannot prove.

## Backend and TypeScript

- Keep `strict`, `noUncheckedIndexedAccess`, and
  `exactOptionalPropertyTypes` enabled. Use `unknown` for untrusted input,
  narrow it at the boundary, and give exported operations explicit return
  types where they clarify the contract. Avoid `any`, broad casts and
  non-null assertions unless an invariant is established immediately nearby.
- Keep HTTP route handlers thin: parse and validate input, check access,
  call a feature operation, and map known failures to safe responses. Pass
  typed values to storage; do not pass Fastify request/reply objects into
  database or filesystem code. Keep `createApp` separate from `server.ts` so
  tests can construct the app without opening a listener.
- Treat each feature directory as the default module boundary. Public
  exports should have a clear purpose; avoid circular imports and imports
  through another feature's private implementation. Introduce a domain or
  use-case layer only when the current feature logic becomes repeated or
  difficult to test.
- Await promises that affect requests or durable state. Do not leave floating
  promises. Use `try/finally` for locks, transactions, clients and temporary
  resources. Preserve the original error when cleanup also fails, while
  making cleanup failures observable where possible. Return safe, consistent
  HTTP errors without leaking secrets, SQL, or filesystem paths.
- Keep SQL parameterized. Represent schema changes as ordered migrations.
  Make filesystem/database transitions explicit and recoverable; never assume
  the two commit atomically. Preserve idempotent upload behavior and check
  immutable identifiers, checksums, lengths, and installation scope.
- Read and validate environment variables in `config.ts`. Keep secrets out
  of source, logs, responses, test snapshots and checked-in examples. Use
  Fastify's request-aware logging if adding structured request logs; CLI
  entry points may use concise `console` output for operators.
- Use the repo's ESM imports with `.js` specifiers in TypeScript source.
  Format with Prettier. Keep `*.test.ts` near the code under test and use
  `backend/test/` for shared test fixtures.

## HTTP contract, persistence, and security

- `api/openapi.yaml` is the cross-language contract. When changing a route,
  payload, failure status, or limit, update it and both sides' parsers/tests in
  the same change. Do not trust a TypeScript interface or Dart model to
  validate network input at runtime.
- Reject malformed or out-of-scope requests at the boundary. Bound body size,
  response size, time, pagination and file reads. Preserve the existing rules
  for project identity and destination URL before sending credentials or
  originals. Avoid redirects for sensitive requests.
- Prefer explicit state names and transitions (`pending`, `complete`,
  `attention`, `uploaded`) to independent booleans that can contradict each
  other. Design retries and interrupted operations before the happy path.
- For data migrations, document the upgrade and rollback/recovery consequence.
  Never edit a migration already deployed; add a new migration. Changes to
  capture storage, observation records, photos or backup bundles require tests
  for interrupted, duplicate and corrupt-data cases.

## Tests and review

- Test observable behavior and invariants, including failures and retries.
  Prefer small deterministic fixtures and fakes at external boundaries. Do
  not write tests that merely repeat the implementation or assert private
  method structure. Fix the cause of flaky tests rather than adding sleeps.
- Match the test to the risk: unit tests for parsing/state rules, widget tests
  for UI states, Fastify injection tests for HTTP behavior, PostgreSQL tests
  for transactions/migrations, device integration tests for native behavior.
  A documentation-only change needs link/content review, not a full device run.
- Before a code PR, run the relevant local checks. CI runs backend format,
  lint, typecheck, tests and build; Python stabilisation tests; Flutter format,
  analysis and tests. Android APK builds
  and device integration tests are local checks. Do not claim a platform was
  verified when its check was not run.
- A local pre-commit hook can run the quick, deterministic checks (`dart format
  --output=none --set-exit-if-changed`, `dart analyze`, backend `npm run
  format:check`, `npm run lint`, and `npm run typecheck`). Keep hooks optional
  and fast enough for daily use. Do not let a hook silently rewrite staged
  files or replace CI; run slower test and device gates before a PR. If a
  shared hook is added, document its installation and use only the tool
  versions pinned by this repository.
- In review, ask: Can a new contributor identify the owner of this behavior?
  Are names and units clear? Is the same rule implemented twice? Are external
  inputs validated? Are async failures and cleanup handled? Are failure/retry
  paths safe? Did the API contract and tests change with behavior? Is a comment
  explaining a genuine constraint?

## Existing code and adoption

This guide sets the standard for new work and reviews of code being edited.
The repository already has feature grouping, strict TypeScript options,
Flutter lints, automated format checks, persistence and retry tests, and a
versioned OpenAPI contract. Continue to rename unclear locals and simplify
mixed workflows as related code is changed, while preserving their tested
behavior.

The backend runs Oxlint's TypeScript 7-aware rules in CI alongside Prettier
and typechecking. `backend/.oxlintrc.json` checks floating promises, misused
promises and unsafe assignments in production source. Tests remain covered by
their execution and Prettier; top-level `node:test` calls otherwise appear as
false-positive floating promises. The `checksVoidReturn` subcheck is off
because Fastify's async hook signatures trigger false positives; the other
misused-promise checks remain on. Keep this configuration local to the single
backend; the reference guide's shared organization package is unnecessary
here.

## References

- [Flutter architecture recommendations](https://docs.flutter.dev/app-architecture/recommendations): UI/data separation, repositories, one-way data flow, immutable data, dependency injection and testing. These are recommendations to adapt to this app, not a mandate to add layers or packages.
- [Node.js and TypeScript coding standards](https://nodejs.codeguides.io/governance/coding-standards/): strict TypeScript, lint/format gates, explicit async handling, module boundaries and naming. This repository keeps its existing TypeScript `snake_case.ts` filenames and does not need the article's multi-repository shared config package.
- [Oxlint type-aware linting](https://oxc.rs/docs/guide/usage/linter/type-aware.html): the TypeScript 7-compatible implementation used for this backend's lint gate.

If a rule conflicts with a demonstrated project need, record the reason near
the relevant code or in a short design note and keep the exception narrow.
