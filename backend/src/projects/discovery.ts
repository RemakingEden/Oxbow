import { installationId } from "./installation.js";
import type { FastifyInstance } from "fastify";
import type { Pool } from "pg";
import type { Config } from "../config.js";

export function registerDiscovery(
  app: FastifyInstance,
  pool: Pool,
  config: Config,
): void {
  const unavailable = { error: "Project temporarily unavailable" };
  app.get(
    "/api/v1/project",
    {
      schema: {
        response: {
          503: {
            type: "object",
            required: ["error"],
            properties: { error: { type: "string" } },
          },
          200: {
            type: "object",
            additionalProperties: false,
            required: [
              "installationId",
              "name",
              "apiVersion",
              "allowVisitorSpotCreation",
              "map",
            ],
            properties: {
              installationId: { type: "string", format: "uuid" },
              name: { type: "string" },
              apiVersion: { type: "integer", const: 1 },
              allowVisitorSpotCreation: { type: "boolean" },
              map: {
                type: "object",
                additionalProperties: false,
                required: ["tileUrl", "attribution"],
                properties: {
                  tileUrl: { type: "string" },
                  attribution: { type: "string" },
                },
              },
              stabilisation: {
                type: "object",
                additionalProperties: false,
                required: [
                  "enabled",
                  "methods",
                  "defaultMethod",
                  "showOnlyReadyDefault",
                ],
                properties: {
                  enabled: { type: "boolean" },
                  methods: { type: "array", items: { type: "string" } },
                  defaultMethod: { type: "string" },
                  showOnlyReadyDefault: { type: "boolean" },
                },
              },
              uploadImage: {
                type: "object",
                nullable: true,
                additionalProperties: false,
                required: ["maxEdge", "quality"],
                properties: {
                  maxEdge: { type: "integer", minimum: 320, maximum: 4096 },
                  quality: { type: "integer", minimum: 40, maximum: 95 },
                  maxBytes: { type: "integer", minimum: 1, maximum: 26214400 },
                },
              },
            },
          },
        },
      },
    },
    async (_request, reply) => {
      try {
        const currentInstallationId = await installationId(pool);
        if (!currentInstallationId) return reply.code(503).send(unavailable);
        return {
          installationId: currentInstallationId,
          name: config.name,
          apiVersion: 1,
          allowVisitorSpotCreation: config.allowVisitorSpotCreation,
          map: config.map,
          stabilisation: config.stabilisation.enabled
            ? config.stabilisation
            : {
                enabled: false,
                methods: [],
                defaultMethod: "original",
                showOnlyReadyDefault: false,
              },
          uploadImage:
            config.uploadImage === null
              ? null
              : {
                  ...config.uploadImage,
                  ...(config.uploadImageMaxBytes === null
                    ? {}
                    : { maxBytes: config.uploadImageMaxBytes }),
                },
        };
      } catch {
        return reply.code(503).send(unavailable);
      }
    },
  );
  app.get("/health/ready", async (_request, reply) => {
    try {
      await pool.query("SELECT 1");
      return { status: "ready" };
    } catch {
      return reply.code(503).send(unavailable);
    }
  });
  app.get("/health/live", async () => ({ status: "live" }));
}
