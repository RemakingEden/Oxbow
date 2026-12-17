import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import { test } from "node:test";
import { readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";
import pg from "pg";
import Fastify from "fastify";
import sharp from "sharp";
import { fixture, manifest, bytes } from "../../test/spot_fixture.js";
import { createApp } from "../app.js";
import { readConfig } from "../config.js";
import { PhotoFiles } from "./photo_files.js";
import { registerSpots } from "./routes.js";

const testContributor = randomUUID();
const secret = "a".repeat(64);
function config(root: string, visitor = true) {
  return readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: secret,
    PHOTO_DIRECTORY: root,
    ALLOW_VISITOR_SPOT_CREATION: String(visitor),
  });
}
function multipart(
  metadata: unknown,
  image = bytes,
  suffix = "",
  fileType = "image/jpeg",
) {
  const boundary = "rewilding-test-boundary";
  return {
    headers: {
      "x-oxbow-contributor": testContributor,
      "content-type": `multipart/form-data; boundary=${boundary}`,
    },
    payload: Buffer.concat([
      Buffer.from(
        `--${boundary}\r\nContent-Disposition: form-data; name="metadata"\r\n\r\n${JSON.stringify(metadata)}\r\n--${boundary}\r\nContent-Disposition: form-data; name="image"; filename="../../untrusted.jpg"\r\nContent-Type: ${fileType}\r\n\r\n`,
      ),
      image,
      Buffer.from(`\r\n${suffix}--${boundary}--\r\n`),
    ]),
  };
}

test("daily project limit returns 429 with Retry-After while completed retry still works", async () => {
  const f = await fixture();
  const settings = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: secret,
    PHOTO_DIRECTORY: f.root,
    ALLOW_VISITOR_SPOT_CREATION: "true",
    PROJECT_DAILY_UPLOAD_COUNT: "1",
  });
  const app = await createApp(f.pool, settings);
  const first = multipart(manifest());
  const headers = { ...first.headers, "x-rewilding-installation": f.id };
  const url = `/api/v1/spots/${randomUUID()}`;
  try {
    assert.equal(
      (await app.inject({ method: "PUT", url, ...first, headers })).statusCode,
      200,
    );
    const denied = await app.inject({
      method: "PUT",
      url: `/api/v1/spots/${randomUUID()}`,
      ...multipart(manifest()),
      headers,
    });
    assert.equal(denied.statusCode, 429, denied.body);
    assert.ok(Number(denied.headers["retry-after"]) > 0);
    assert.equal(
      (await app.inject({ method: "PUT", url, ...first, headers })).statusCode,
      200,
    );
  } finally {
    await app.close();
    await f.close();
  }
});

test("invalid JPEG facts do not consume the daily upload allowance", async () => {
  const f = await fixture();
  const settings = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: secret,
    PHOTO_DIRECTORY: f.root,
    ALLOW_VISITOR_SPOT_CREATION: "true",
    PROJECT_DAILY_UPLOAD_COUNT: "1",
  });
  const app = await createApp(f.pool, settings);
  const invalid = manifest();
  invalid.image.checksum = "0".repeat(64);
  const headers = { "x-rewilding-installation": f.id };
  try {
    const rejected = await app.inject({
      method: "PUT",
      url: `/api/v1/spots/${randomUUID()}`,
      ...multipart(invalid),
      headers: { ...multipart(invalid).headers, ...headers },
    });
    assert.equal(rejected.statusCode, 422, rejected.body);
    const good = multipart(manifest());
    const accepted = await app.inject({
      method: "PUT",
      url: `/api/v1/spots/${randomUUID()}`,
      ...good,
      headers: { ...good.headers, ...headers },
    });
    assert.equal(accepted.statusCode, 200, accepted.body);
  } finally {
    await app.close();
    await f.close();
  }
});

test("a compressed project stores the upload JPEG unchanged and rejects a larger one", async () => {
  const f = await fixture();
  const settings = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: secret,
    PHOTO_DIRECTORY: f.root,
    ALLOW_VISITOR_SPOT_CREATION: "true",
    UPLOAD_IMAGE_COMPRESSION: "true",
    UPLOAD_IMAGE_MAX_EDGE: "1000",
    UPLOAD_IMAGE_MAX_BYTES: "5242880",
  });
  const app = await createApp(f.pool, settings);
  const makeJpeg = (width: number) =>
    sharp({ create: { width, height: 900, channels: 3, background: "green" } })
      .jpeg({ quality: 85 })
      .toBuffer();
  const send = async (image: Buffer) => {
    const metadata = manifest();
    metadata.image.checksum = createHash("sha256").update(image).digest("hex");
    metadata.image.length = image.length;
    const body = multipart(metadata, image);
    const response = await app.inject({
      method: "PUT",
      url: `/api/v1/spots/${randomUUID()}`,
      ...body,
      headers: { ...body.headers, "x-rewilding-installation": f.id },
    });
    return { response, metadata };
  };
  try {
    const accepted = await makeJpeg(1000);
    const saved = await send(accepted);
    assert.equal(saved.response.statusCode, 200, saved.response.body);
    assert.deepEqual(
      await new PhotoFiles(f.root).original(
        saved.metadata.observationId,
        saved.metadata.image,
      ),
      accepted,
    );
    const denied = await send(await makeJpeg(1001));
    assert.equal(denied.response.statusCode, 413, denied.response.body);
  } finally {
    await app.close();
    await f.close();
  }
});

test("a compressed project refuses an upload above its byte limit", async () => {
  const f = await fixture();
  const image = await sharp({
    create: { width: 1000, height: 900, channels: 3, background: "green" },
  })
    .jpeg({ quality: 85 })
    .toBuffer();
  const settings = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: secret,
    PHOTO_DIRECTORY: f.root,
    ALLOW_VISITOR_SPOT_CREATION: "true",
    UPLOAD_IMAGE_COMPRESSION: "true",
    UPLOAD_IMAGE_MAX_EDGE: "1000",
    UPLOAD_IMAGE_MAX_BYTES: String(image.length - 1),
  });
  const app = await createApp(f.pool, settings);
  const metadata = manifest();
  metadata.image.checksum = createHash("sha256").update(image).digest("hex");
  metadata.image.length = image.length;
  const body = multipart(metadata, image);
  try {
    const response = await app.inject({
      method: "PUT",
      url: `/api/v1/spots/${randomUUID()}`,
      ...body,
      headers: { ...body.headers, "x-rewilding-installation": f.id },
    });
    assert.equal(response.statusCode, 413, response.body);
    assert.equal(
      response.json().error,
      "Photograph exceeds the upload size limit",
    );
    assert.equal(
      (
        await f.pool.query(
          "SELECT 1 FROM observations WHERE observation_id=$1",
          [metadata.observationId],
        )
      ).rowCount,
      0,
    );
  } finally {
    await app.close();
    await f.close();
  }
});

test("display image is smaller and original endpoint keeps uploaded bytes", async () => {
  const f = await fixture();
  const settings = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: secret,
    PHOTO_DIRECTORY: f.root,
    ALLOW_VISITOR_SPOT_CREATION: "true",
    DISPLAY_IMAGE_COMPRESSION: "true",
    DISPLAY_IMAGE_MAX_EDGE: "800",
  });
  const app = await createApp(f.pool, settings);
  const original = await sharp({
    create: { width: 1800, height: 900, channels: 3, background: "#abcdef" },
  })
    .jpeg()
    .toBuffer();
  const metadata = manifest();
  metadata.image = {
    ...metadata.image,
    checksum: createHash("sha256").update(original).digest("hex"),
    length: original.length,
  };
  const body = multipart(metadata, original);
  const headers = { ...body.headers, "x-rewilding-installation": f.id };
  try {
    const uploaded = await app.inject({
      method: "PUT",
      url: `/api/v1/spots/${randomUUID()}`,
      ...body,
      headers,
    });
    assert.equal(uploaded.statusCode, 200, uploaded.body);
    const display = await app.inject({
      url: `/api/v1/observations/${metadata.observationId}/display-image`,
      headers,
    });
    assert.equal(display.statusCode, 200, display.body);
    assert.equal(
      display.headers["x-arta-image-sha256"],
      createHash("sha256").update(display.rawPayload).digest("hex"),
    );
    assert.equal(
      Number(display.headers["content-length"]),
      display.rawPayload.length,
    );
    assert.equal((await sharp(display.rawPayload).metadata()).width, 800);
    const source = await app.inject({
      url: `/api/v1/observations/${metadata.observationId}/image`,
      headers,
    });
    assert.deepEqual(source.rawPayload, original);
  } finally {
    await app.close();
    await f.close();
  }
});

test("display endpoint serves stored upload JPEG unchanged when display compression is off", async () => {
  const f = await fixture();
  const settings = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: secret,
    PHOTO_DIRECTORY: f.root,
    ALLOW_VISITOR_SPOT_CREATION: "true",
    DISPLAY_IMAGE_COMPRESSION: "false",
  });
  const app = await createApp(f.pool, settings);
  const storedJpeg = await sharp({
    create: { width: 1800, height: 900, channels: 3, background: "#abcdef" },
  })
    .jpeg({ quality: 85 })
    .toBuffer();
  const metadata = manifest();
  metadata.image = {
    ...metadata.image,
    checksum: createHash("sha256").update(storedJpeg).digest("hex"),
    length: storedJpeg.length,
  };
  const body = multipart(metadata, storedJpeg);
  const headers = { ...body.headers, "x-rewilding-installation": f.id };
  try {
    const uploaded = await app.inject({
      method: "PUT",
      url: `/api/v1/spots/${randomUUID()}`,
      ...body,
      headers,
    });
    assert.equal(uploaded.statusCode, 200, uploaded.body);
    const displayed = await app.inject({
      url: `/api/v1/observations/${metadata.observationId}/display-image`,
      headers,
    });
    assert.equal(displayed.statusCode, 200, displayed.body);
    assert.deepEqual(displayed.rawPayload, storedJpeg);
    assert.equal(
      displayed.headers["x-arta-image-sha256"],
      metadata.image.checksum,
    );
  } finally {
    await app.close();
    await f.close();
  }
});

for (const streamError of [
  new Error("stream read failed"),
  new SyntaxError("stream read failed"),
])
  test(`unexpected ${streamError.name} from multipart stream returns 503`, async () => {
    const f = await fixture();
    const app = Fastify();
    app.addHook("preHandler", async (request) => {
      Object.defineProperty(request, "parts", {
        value: () => {
          throw streamError;
        },
      });
    });
    registerSpots(app, f.pool, config(f.root), new PhotoFiles(f.root));
    try {
      const body = multipart(manifest());
      const response = await app.inject({
        method: "PUT",
        url: `/api/v1/spots/${randomUUID()}`,
        ...body,
        headers: { ...body.headers, "x-rewilding-installation": f.id },
      });
      assert.equal(response.statusCode, 503);
      assert.match(response.json().error, /temporarily unavailable/);
    } finally {
      await app.close();
      await f.close();
    }
  });

test("PUT/read/retry/restart preserve original and project-owned acknowledgement", async () => {
  const f = await fixture();
  try {
    let app = await createApp(f.pool, config(f.root));
    const spot = randomUUID(),
      metadata = manifest();
    const request = {
      method: "PUT" as const,
      url: `/api/v1/spots/${spot}`,
      ...multipart(metadata),
    };
    request.headers = { ...request.headers, "x-rewilding-installation": f.id };
    const first = await app.inject(request);
    assert.equal(first.statusCode, 200, first.body);
    const receipt = first.json();
    assert.equal(receipt.installationId, f.id);
    assert.equal(receipt.spotId, spot);
    assert.equal(receipt.observationId, metadata.observationId);
    assert.equal(receipt.checksum, metadata.image.checksum);
    assert.deepEqual((await app.inject(request)).json(), receipt);
    await app.close();
    app = await createApp(f.pool, config(f.root));
    const headers = { "x-rewilding-installation": f.id };
    const detail = await app.inject({ url: request.url, headers });
    assert.equal(detail.statusCode, 200);
    assert.deepEqual(detail.json().metadata, metadata);
    const photo = await app.inject({
      url: `/api/v1/observations/${metadata.observationId}/image`,
      headers,
    });
    assert.equal(photo.statusCode, 200);
    assert.equal(photo.headers["content-type"], "image/jpeg");
    assert.deepEqual(photo.rawPayload, bytes);
    await app.close();
  } finally {
    await f.close();
  }
});

test("manual baseline publishes its chosen pin without inventing a GPS fix", async () => {
  const f = await fixture();
  try {
    const app = await createApp(f.pool, config(f.root));
    const spot = randomUUID();
    const metadata = {
      ...manifest(),
      position: null,
      spotPosition: { latitude: 52.5, longitude: -1.25 },
      spotPositionSelection: "userConfirmed",
    };
    const body = multipart(metadata);
    const request = {
      method: "PUT" as const,
      url: `/api/v1/spots/${spot}`,
      ...body,
      headers: { ...body.headers, "x-rewilding-installation": f.id },
    };
    const first = await app.inject(request);
    assert.equal(first.statusCode, 200, first.body);
    assert.deepEqual((await app.inject(request)).json(), first.json());
    const feed = await app.inject({
      url: "/api/v1/spots",
      headers: { "x-rewilding-installation": f.id },
    });
    assert.deepEqual(feed.json().spots[0].position, metadata.spotPosition);
    const changed = multipart({
      ...metadata,
      spotPosition: { latitude: 52.6, longitude: -1.25 },
    });
    const conflict = await app.inject({
      method: "PUT",
      url: `/api/v1/spots/${spot}`,
      ...changed,
      headers: { ...changed.headers, "x-rewilding-installation": f.id },
    });
    assert.equal(conflict.statusCode, 409);
    await app.close();
  } finally {
    await f.close();
  }
});

test("post-photo GPS selection requires a matching accurate map reading", async () => {
  const f = await fixture();
  try {
    const app = await createApp(f.pool, config(f.root));
    const base = manifest();
    const metadata = {
      ...base,
      position: null,
      spotPosition: { latitude: 52.5, longitude: -1.25 },
      spotPositionSelection: "accurateGps",
      spotGps: {
        latitude: 52.5,
        longitude: -1.25,
        accuracy: 9,
        measuredAt: base.capturedAt,
      },
    };
    const send = async (value: unknown) => {
      const body = multipart(value);
      return app.inject({
        method: "PUT",
        url: `/api/v1/spots/${randomUUID()}`,
        ...body,
        headers: { ...body.headers, "x-rewilding-installation": f.id },
      });
    };
    assert.equal((await send(metadata)).statusCode, 200);
    for (const changed of [
      { ...metadata, spotGps: undefined },
      { ...metadata, spotGps: { ...metadata.spotGps, accuracy: 26 } },
      { ...metadata, spotGps: { ...metadata.spotGps, latitude: 52.6 } },
      { ...metadata, spotPositionSelection: "userConfirmed" },
      { ...metadata, spotPosition: undefined },
    ])
      assert.equal((await send(changed)).statusCode, 400);
    await app.close();
  } finally {
    await f.close();
  }
});

test("a manual pin keeps an imprecise capture-time reading truthful", async () => {
  const f = await fixture();
  try {
    const app = await createApp(f.pool, config(f.root));
    const base = manifest();
    const metadata = {
      ...base,
      position: { ...base.position, accuracy: 100 },
      spotPosition: { latitude: 52.5, longitude: -1.25 },
      spotPositionSelection: "userConfirmed",
    };
    const body = multipart(metadata);
    const response = await app.inject({
      method: "PUT",
      url: `/api/v1/spots/${randomUUID()}`,
      ...body,
      headers: { ...body.headers, "x-rewilding-installation": f.id },
    });
    assert.equal(response.statusCode, 200, response.body);
    await app.close();
  } finally {
    await f.close();
  }
});

for (const visitor of [false, true]) {
  test(`real upload enforces current visitor policy ${visitor}, credentials and installation`, async () => {
    const f = await fixture();
    try {
      const app = await createApp(f.pool, config(f.root, visitor));
      const spot = randomUUID(),
        metadata = manifest();
      const send = (headers: Record<string, string>) =>
        app.inject({
          method: "PUT",
          url: `/api/v1/spots/${spot}`,
          ...multipart(metadata),
          headers: { ...multipart(metadata).headers, ...headers },
        });
      assert.equal((await send({})).statusCode, 400);
      assert.equal(
        (
          await send({
            "x-rewilding-installation": randomUUID(),
            authorization: `Bearer ${secret}`,
          })
        ).statusCode,
        409,
      );
      assert.equal(
        (
          await send({
            "x-rewilding-installation": f.id,
            authorization: `Bearer ${"b".repeat(64)}`,
          })
        ).statusCode,
        401,
      );
      assert.equal(
        (await send({ "x-rewilding-installation": f.id })).statusCode,
        visitor ? 200 : 403,
      );
      assert.equal(
        (
          await send({
            "x-rewilding-installation": f.id,
            authorization: `Bearer ${secret}`,
          })
        ).statusCode,
        200,
      );
      assert.equal(
        (await app.inject({ url: `/api/v1/spots/${spot}` })).statusCode,
        400,
      );
      await app.close();
      const changed = await createApp(f.pool, {
        ...config(f.root, false),
        adminSecret: "b".repeat(64),
      });
      const retry = await changed.inject({
        method: "PUT",
        url: `/api/v1/spots/${spot}`,
        ...multipart(metadata),
        headers: {
          ...multipart(metadata).headers,
          "x-rewilding-installation": f.id,
          authorization: `Bearer ${secret}`,
        },
      });
      assert.equal(retry.statusCode, 401);
      await changed.close();
    } finally {
      await f.close();
    }
  });
}

test("invalid metadata, checksums, unsupported media and multipart extras never publish", async () => {
  const f = await fixture();
  try {
    const app = await createApp(f.pool, config(f.root));
    const valid = manifest();
    const malformedJson = multipart(valid);
    malformedJson.payload = Buffer.from(
      malformedJson.payload.toString().replace(JSON.stringify(valid), "{"),
    );
    const cases: Array<[ReturnType<typeof multipart>, number]> = [
      [malformedJson, 400],
      [multipart({ ...valid, name: " " }), 400],
      [multipart({ ...valid, capturedAt: "2026-02-30T12:00:00.000Z" }), 400],
      [multipart({ ...valid, extra: "discard me" }), 400],
      [
        multipart({ ...valid, position: { ...valid.position, accuracy: 26 } }),
        400,
      ],
      [
        multipart({
          ...valid,
          image: { ...valid.image, checksum: "0".repeat(64) },
        }),
        422,
      ],
      [
        multipart({
          ...valid,
          image: { ...valid.image, length: bytes.length + 1 },
        }),
        422,
      ],
      [multipart(valid, bytes, "", "image/png"), 415],
      [
        multipart(
          valid,
          bytes,
          '--rewilding-test-boundary\r\nContent-Disposition: form-data; name="extra"\r\n\r\nextra\r\n',
        ),
        400,
      ],
    ];
    for (const [body, expected] of cases) {
      const result = await app.inject({
        method: "PUT",
        url: `/api/v1/spots/${randomUUID()}`,
        ...body,
        headers: { ...body.headers, "x-rewilding-installation": f.id },
      });
      assert.equal(result.statusCode, expected, result.body);
    }
    const oversized = multipart(valid, Buffer.alloc(25 * 1024 * 1024 + 1));
    assert.equal(
      (
        await app.inject({
          method: "PUT",
          url: `/api/v1/spots/${randomUUID()}`,
          ...oversized,
          headers: { ...oversized.headers, "x-rewilding-installation": f.id },
        })
      ).statusCode,
      413,
    );
    const truncated = multipart(valid);
    truncated.payload = truncated.payload.subarray(
      0,
      truncated.payload.length - 25,
    );
    assert.equal(
      (
        await app.inject({
          method: "PUT",
          url: `/api/v1/spots/${randomUUID()}`,
          ...truncated,
          headers: { ...truncated.headers, "x-rewilding-installation": f.id },
        })
      ).statusCode,
      400,
    );
    assert.equal(
      (await f.pool.query("SELECT count(*) FROM spot_baselines")).rows[0].count,
      "0",
    );
    await app.close();
  } finally {
    await f.close();
  }
});

test("storage errors are safe and leave originals untouched", async () => {
  const f = await fixture();
  try {
    const app = await createApp(f.pool, config(f.root));
    const spot = randomUUID(),
      metadata = manifest();
    const body = multipart(metadata),
      headers = { ...body.headers, "x-rewilding-installation": f.id };
    assert.equal(
      (
        await app.inject({
          method: "PUT",
          url: `/api/v1/spots/${spot}`,
          ...body,
          headers,
        })
      ).statusCode,
      200,
    );
    const original = join(f.root, "originals", metadata.observationId + ".jpg");
    await writeFile(original, "broken");
    for (const url of [
      `/api/v1/spots/${spot}`,
      `/api/v1/observations/${metadata.observationId}/image`,
    ]) {
      const response = await app.inject({ url, headers });
      assert.equal(response.statusCode, 503);
      assert.ok(!response.body.includes(f.root));
      assert.ok(!response.body.includes(secret));
    }
    assert.equal(await readFile(original, "utf8"), "broken");
    await app.close();
  } finally {
    await f.close();
  }
});

test("JSON metadata parts and canonical property ordering support ordinary multipart clients", async () => {
  const f = await fixture();
  try {
    const app = await createApp(f.pool, config(f.root));
    const spot = randomUUID(),
      metadata = manifest();
    const body = multipart(metadata);
    body.payload = Buffer.from(
      body.payload
        .toString("latin1")
        .replace(
          'name="metadata"\r\n',
          'name="metadata"\r\nContent-Type: application/json\r\n',
        ),
      "latin1",
    );
    const first = await app.inject({
      method: "PUT",
      url: `/api/v1/spots/${spot}`,
      ...body,
      headers: { ...body.headers, "x-rewilding-installation": f.id },
    });
    assert.equal(first.statusCode, 200, first.body);
    const reordered = Object.fromEntries(Object.entries(metadata).reverse());
    const retry = multipart(reordered);
    assert.deepEqual(
      (
        await app.inject({
          method: "PUT",
          url: `/api/v1/spots/${spot}`,
          ...retry,
          headers: { ...retry.headers, "x-rewilding-installation": f.id },
        })
      ).json(),
      first.json(),
    );
    await app.close();
  } finally {
    await f.close();
  }
});

test("unavailable database and unwritable photo storage fail closed without leaking details", async () => {
  const f = await fixture();
  const broken = new pg.Pool({
    connectionString: "postgres://unused@127.0.0.1:1/none",
    connectionTimeoutMillis: 100,
  });
  try {
    const blocked = join(f.root, "not-a-directory");
    await writeFile(blocked, "blocked");
    for (const [pool, root] of [
      [broken, f.root],
      [f.pool, blocked],
    ] as const) {
      const app = await createApp(pool, config(root));
      const body = multipart(manifest());
      const response = await app.inject({
        method: "PUT",
        url: `/api/v1/spots/${randomUUID()}`,
        ...body,
        headers: { ...body.headers, "x-rewilding-installation": f.id },
      });
      assert.equal(response.statusCode, 503);
      assert.ok(!response.body.includes(f.root));
      assert.ok(!response.body.includes(secret));
      await app.close();
    }
    assert.equal(
      (await f.pool.query("SELECT count(*) FROM spot_baselines")).rows[0].count,
      "0",
    );
  } finally {
    await broken.end();
    await f.close();
  }
});

test("wrong multipart order, duplicate images, missing fields and large metadata never publish", async () => {
  const f = await fixture();
  try {
    const app = await createApp(f.pool, config(f.root));
    const original = multipart(manifest());
    const parts = original.payload
      .toString("latin1")
      .split("--rewilding-test-boundary");
    const bodies = [
      Buffer.from(
        [parts[0], parts[2], parts[1], parts[3]].join(
          "--rewilding-test-boundary",
        ),
        "latin1",
      ),
      Buffer.from(
        [parts[0], parts[1], parts[2], parts[2], parts[3]].join(
          "--rewilding-test-boundary",
        ),
        "latin1",
      ),
      Buffer.from(
        original.payload
          .toString("latin1")
          .replace('name="metadata"', 'name="unexpected"'),
        "latin1",
      ),
      multipart({ ...manifest(), name: "a".repeat(17000) }).payload,
    ];
    for (const payload of bodies) {
      const response = await app.inject({
        method: "PUT",
        url: `/api/v1/spots/${randomUUID()}`,
        payload,
        headers: { ...original.headers, "x-rewilding-installation": f.id },
      });
      assert.equal(response.statusCode, 400, response.body);
    }
    const invalidId = await app.inject({
      method: "PUT",
      url: "/api/v1/spots/not-a-uuid",
      ...original,
      headers: { ...original.headers, "x-rewilding-installation": f.id },
    });
    assert.equal(invalidId.statusCode, 400);
    assert.equal(
      (await f.pool.query("SELECT count(*) FROM spot_baselines")).rows[0].count,
      "0",
    );
    await app.close();
  } finally {
    await f.close();
  }
});
