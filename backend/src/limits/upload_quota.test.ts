import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { test } from "node:test";
import { fixture } from "../../test/spot_fixture.js";
import { UploadQuota, UploadQuotaExceeded } from "./upload_quota.js";

const at = new Date("2026-12-06T12:00:00Z");
function request(spotId = randomUUID(), captureId = randomUUID(), now = at) {
  return { spotId, captureId, checksum: "a".repeat(64), imageBytes: 10, now };
}

for (const field of [
  "projectDailyUploadCount",
  "projectDailyUploadBytes",
  "spotDailyUploadCount",
  "spotDailyUploadBytes",
] as const) {
  test(`${field} rejects the next upload and preserves the retry window`, async () => {
    const db = await fixture();
    try {
      const quota = new UploadQuota({
        [field]: field.endsWith("Bytes") ? 10 : 1,
      });
      const first = request();
      await quota.reserve(db.pool, first);
      const next = request(first.spotId);
      await assert.rejects(quota.reserve(db.pool, next), (error) => {
        assert.ok(error instanceof UploadQuotaExceeded);
        assert.equal(error.retryAfterSeconds, 43200);
        return true;
      });
      await quota.reserve(db.pool, first);
    } finally {
      await db.close();
    }
  });
}

test("two concurrent uploads cannot take the same final slot", async () => {
  const db = await fixture();
  try {
    const quota = new UploadQuota({ projectDailyUploadCount: 1 });
    const results = await Promise.allSettled([
      quota.reserve(db.pool, request()),
      quota.reserve(db.pool, request()),
    ]);
    assert.equal(
      results.filter((result) => result.status === "fulfilled").length,
      1,
    );
    assert.ok(
      results.find((result) => result.status === "rejected")?.reason instanceof
        UploadQuotaExceeded,
    );
  } finally {
    await db.close();
  }
});

test("capture ID cannot be reused with different image facts", async () => {
  const db = await fixture();
  try {
    const quota = new UploadQuota({ projectDailyUploadCount: 1 });
    const capture = request();
    await quota.reserve(db.pool, capture);
    await assert.rejects(
      quota.reserve(db.pool, { ...capture, checksum: "b".repeat(64) }),
      /capture ID/i,
    );
  } finally {
    await db.close();
  }
});

test("an uncompleted reservation can be retried on the next UTC day", async () => {
  const db = await fixture();
  try {
    const quota = new UploadQuota({ projectDailyUploadCount: 1 });
    const first = request(
      randomUUID(),
      randomUUID(),
      new Date("2026-12-06T23:59:59Z"),
    );
    await quota.reserve(db.pool, first);
    const nextDay = new Date("2026-12-07T00:00:00Z");
    await quota.reserve(db.pool, { ...first, now: nextDay });
    await assert.rejects(
      quota.reserve(db.pool, request(randomUUID(), randomUUID(), nextDay)),
      UploadQuotaExceeded,
    );
  } finally {
    await db.close();
  }
});

test("old unused reservations expire without consuming future days", async () => {
  const db = await fixture();
  try {
    const quota = new UploadQuota({ projectDailyUploadCount: 1 });
    const old = request(
      randomUUID(),
      randomUUID(),
      new Date("2026-12-01T12:00:00Z"),
    );
    await quota.reserve(db.pool, old);
    await quota.reserve(
      db.pool,
      request(randomUUID(), randomUUID(), new Date("2026-12-10T12:00:00Z")),
    );
    const count = await db.pool.query(
      "SELECT COUNT(*)::integer AS total FROM upload_reservations",
    );
    assert.equal(count.rows[0].total, 1);
  } finally {
    await db.close();
  }
});

test("canceling a review releases its daily slot", async () => {
  const db = await fixture();
  try {
    const quota = new UploadQuota({ projectDailyUploadCount: 1 });
    const reviewId = randomUUID();
    const first = request();
    await quota.reserve(db.pool, { ...first, reviewId });
    await quota.releaseReview(db.pool, reviewId, first.captureId);
    await quota.releaseReview(db.pool, reviewId, first.captureId);
    await quota.reserve(db.pool, request());
  } finally {
    await db.close();
  }
});

test("a canonical upload cannot be refunded by an earlier review cancellation", async () => {
  const db = await fixture();
  try {
    const quota = new UploadQuota({ projectDailyUploadCount: 1 });
    const reviewId = randomUUID();
    const first = request();
    await quota.reserve(db.pool, { ...first, reviewId });
    await quota.reserve(db.pool, first);
    await quota.releaseReview(db.pool, reviewId, first.captureId);
    await assert.rejects(
      quota.reserve(db.pool, request()),
      UploadQuotaExceeded,
    );
  } finally {
    await db.close();
  }
});
