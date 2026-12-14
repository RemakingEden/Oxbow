import assert from "node:assert/strict";
import { test } from "node:test";
import Fastify from "fastify";
import { registerPublicBrowserReads } from "./public_browser_reads.js";

const spotId = "11111111-1111-4111-8111-111111111111";

test("browser reads allow only public GET routes and the installation header", async () => {
  const app = Fastify();
  registerPublicBrowserReads(app);
  app.get("/api/v1/project", async () => ({ name: "Meadow" }));
  app.get("/api/v1/spots/:spotId/observations", async () => ({
    observations: [],
  }));
  app.get("/api/v1/spots/:spotId/stabilisation", async () => ({
    methods: [],
  }));
  app.get(
    "/api/v1/observations/:observationId/stabilised/:method/image",
    async () => "image",
  );
  app.get("/api/v1/admin/removed-spots", async () => ({ spots: [] }));
  try {
    const project = await app.inject({ method: "GET", url: "/api/v1/project" });
    assert.equal(project.headers["access-control-allow-origin"], "*");

    const history = await app.inject({
      method: "GET",
      url: `/api/v1/spots/${spotId}/observations?limit=200`,
    });
    assert.equal(history.headers["access-control-allow-origin"], "*");

    const status = await app.inject({
      method: "GET",
      url: `/api/v1/spots/${spotId}/stabilisation?limit=200`,
    });
    assert.equal(status.headers["access-control-allow-origin"], "*");

    const aligned = await app.inject({
      method: "GET",
      url: `/api/v1/observations/${spotId}/stabilised/sift_similarity/image?format=webp`,
    });
    assert.equal(aligned.headers["access-control-allow-origin"], "*");

    const preflight = await app.inject({
      method: "OPTIONS",
      url: `/api/v1/spots/${spotId}/observations?limit=200`,
      headers: {
        origin: "https://viewer.example",
        "access-control-request-method": "GET",
        "access-control-request-headers": "x-rewilding-installation",
      },
    });
    assert.equal(preflight.statusCode, 204);
    assert.equal(preflight.headers["access-control-allow-origin"], "*");
    assert.equal(
      preflight.headers["access-control-allow-headers"],
      "X-Rewilding-Installation",
    );

    const alignedPreflight = await app.inject({
      method: "OPTIONS",
      url: `/api/v1/observations/${spotId}/stabilised/sift_similarity/image?format=webp`,
      headers: {
        origin: "https://viewer.example",
        "access-control-request-method": "GET",
        "access-control-request-headers": "x-rewilding-installation",
      },
    });
    assert.equal(alignedPreflight.statusCode, 204);

    const secretPreflight = await app.inject({
      method: "OPTIONS",
      url: `/api/v1/spots/${spotId}/observations`,
      headers: {
        "access-control-request-method": "GET",
        "access-control-request-headers":
          "authorization,x-rewilding-installation",
      },
    });
    assert.equal(secretPreflight.statusCode, 404);
    assert.equal(
      secretPreflight.headers["access-control-allow-origin"],
      undefined,
    );

    const admin = await app.inject({
      method: "GET",
      url: "/api/v1/admin/removed-spots",
    });
    assert.equal(admin.headers["access-control-allow-origin"], undefined);
  } finally {
    await app.close();
  }
});
