import type { FastifyInstance } from "fastify";

const uuid =
  "[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}";
const method = "(?:sift_similarity|ecc_rigid|sift_perspective)";
const publicPath = new RegExp(
  `^/api/v1/(?:project|spots(?:/${uuid}(?:/observations|/stabilisation)?)?|observations/${uuid}/(?:display-image|stabilised/${method}/image))$`,
);

function isPublicRead(url: string): boolean {
  return publicPath.test(new URL(url, "https://example.invalid").pathname);
}

export function registerPublicBrowserReads(app: FastifyInstance): void {
  app.addHook("onSend", async (request, reply, payload) => {
    if (request.method === "GET" && isPublicRead(request.url)) {
      reply.header("Access-Control-Allow-Origin", "*");
    }
    return payload;
  });

  app.options("/api/v1/*", async (request, reply) => {
    const requestedMethod = request.headers["access-control-request-method"];
    const requestedHeaders = request.headers["access-control-request-headers"];
    const headers =
      requestedHeaders
        ?.toLowerCase()
        .split(",")
        .map((value) => value.trim()) ?? [];
    if (
      !isPublicRead(request.url) ||
      requestedMethod !== "GET" ||
      headers.some((header) => header !== "x-rewilding-installation")
    ) {
      return reply.code(404).send();
    }
    return reply
      .header("Access-Control-Allow-Origin", "*")
      .header("Access-Control-Allow-Methods", "GET")
      .header("Access-Control-Allow-Headers", "X-Rewilding-Installation")
      .header("Access-Control-Max-Age", "600")
      .code(204)
      .send();
  });
}
