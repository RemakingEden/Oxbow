import assert from "node:assert/strict";
import { test } from "node:test";
import { spawnSync } from "node:child_process";
import { mkdtempSync, writeFileSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

test("unknown maintenance action fails before database access", () => {
  const r = spawnSync(
    process.execPath,
    ["--import", "tsx", "src/maintenance/cli.ts", "invalid"],
    {
      encoding: "utf8",
      env: {
        ...process.env,
        DATABASE_URL: "postgres://never-connect.invalid/test",
      },
    },
  );
  assert.equal(r.status, 1);
  assert.match(r.stderr, /Unknown maintenance action/);
});
test("operator commands require explicit project and refuse existing output before invoking Docker", () => {
  const env = { ...process.env };
  delete env.COMPOSE_PROJECT_NAME;
  const noProject = spawnSync("../scripts/backup-project", ["/unused"], {
    encoding: "utf8",
    env,
  });
  assert.equal(noProject.status, 1);
  assert.match(noProject.stderr, /COMPOSE_PROJECT_NAME is required/);
  const folder = mkdtempSync(join(tmpdir(), "backup-refusal-"));
  try {
    writeFileSync(join(folder, "keep"), "unchanged");
    const existing = spawnSync("../scripts/backup-project", [folder], {
      encoding: "utf8",
      env: { ...env, COMPOSE_PROJECT_NAME: "test-refusal" },
    });
    assert.equal(existing.status, 1);
    assert.match(existing.stderr, /already exists/);
    assert.equal(readFileSync(join(folder, "keep"), "utf8"), "unchanged");
    const invalid = spawnSync("../scripts/restore-project", [folder], {
      encoding: "utf8",
      env: { ...env, COMPOSE_PROJECT_NAME: "../unsafe" },
    });
    assert.equal(invalid.status, 1);
    assert.match(invalid.stderr, /Invalid COMPOSE_PROJECT_NAME/);
  } finally {
    rmSync(folder, { recursive: true, force: true });
  }
});
