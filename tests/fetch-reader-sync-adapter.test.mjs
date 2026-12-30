import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { run } from "../scripts/fetch-reader-sync-adapter.ts";

function sha256(buf) {
  return createHash("sha256").update(buf).digest("hex");
}

async function withServer(files, fn) {
  let hits = 0;
  const server = createServer((req, res) => {
    hits += 1;
    const name = (req.url || "").replace(/^\/+/, "");
    if (Object.prototype.hasOwnProperty.call(files, name)) {
      res.writeHead(200, { "content-type": "application/octet-stream" });
      res.end(files[name]);
      return;
    }
    res.writeHead(404);
    res.end("not found");
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const addr = server.address();
  const baseUrl = `http://127.0.0.1:${addr.port}/`;
  try {
    await fn(baseUrl, () => hits);
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
}

test("fetches locked adapter files, verifies hashes, caches on rerun, and prunes stale files", async () => {
  const dir = mkdtempSync(join(tmpdir(), "reader-sync-fetch-"));
  const out = join(dir, "static", "reader-sync-wasm");
  const lockPath = join(dir, "reader-sync-adapter.lock.json");
  const jsBytes = Buffer.from("export function createAdapter() { return { version: 2 }; }\n");
  const wasmBytes = Buffer.from([0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00]);

  try {
    await withServer(
      { "adapter.js": jsBytes, "adapter.wasm": wasmBytes },
      async (baseUrl, hits) => {
        writeFileSync(
          lockPath,
          JSON.stringify({
            source: baseUrl,
            files: {
              "adapter.js": { sha256: sha256(jsBytes), bytes: jsBytes.length },
              "adapter.wasm": { sha256: sha256(wasmBytes), bytes: wasmBytes.length },
            },
          }),
        );

        const rc1 = await run([out, "--lock", lockPath, "--allow-http"]);
        assert.equal(rc1, 0);
        assert.equal(hits(), 2);
        assert.deepEqual(readFileSync(join(out, "adapter.js")), jsBytes);
        assert.deepEqual(readFileSync(join(out, "adapter.wasm")), wasmBytes);

        writeFileSync(join(out, "stale.tmp"), "remove me");
        const rc2 = await run([out, "--lock", lockPath, "--allow-http"]);
        assert.equal(rc2, 0);
        assert.equal(hits(), 2);
        assert.equal(existsSync(join(out, "stale.tmp")), false);
      },
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("rejects mismatched SHA-256 or byte length and leaves no corrupt file behind", async () => {
  const dir = mkdtempSync(join(tmpdir(), "reader-sync-badsha-"));
  const out = join(dir, "out");
  const lockPath = join(dir, "lock.json");
  const payload = Buffer.from("tampered payload");

  try {
    await withServer({ "adapter.js": payload }, async (baseUrl) => {
      writeFileSync(
        lockPath,
        JSON.stringify({
          source: baseUrl,
          files: {
            "adapter.js": { sha256: "0".repeat(64), bytes: payload.length },
          },
        }),
      );
      const rc = await run([out, "--lock", lockPath, "--allow-http"]);
      assert.equal(rc, 1);
      assert.equal(existsSync(join(out, "adapter.js")), false);

      writeFileSync(
        lockPath,
        JSON.stringify({
          source: baseUrl,
          files: {
            "adapter.js": { sha256: sha256(payload), bytes: payload.length + 1 },
          },
        }),
      );
      const rcLen = await run([out, "--lock", lockPath, "--allow-http"]);
      assert.equal(rcLen, 1);
      assert.equal(existsSync(join(out, "adapter.js")), false);
    });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("rejects unsafe traversal file names and non-https sources by default", async () => {
  const dir = mkdtempSync(join(tmpdir(), "reader-sync-unsafe-"));
  const out = join(dir, "out");
  const lockPath = join(dir, "lock.json");

  try {
    writeFileSync(
      lockPath,
      JSON.stringify({
        source: "https://example.invalid/assets/v2/",
        files: { "../escape.js": { sha256: "a".repeat(64), bytes: 10 } },
      }),
    );
    assert.equal(await run([out, "--lock", lockPath]), 1);

    writeFileSync(
      lockPath,
      JSON.stringify({
        source: "http://127.0.0.1:8080/assets/v2/",
        files: { "adapter.js": { sha256: "a".repeat(64), bytes: 10 } },
      }),
    );
    assert.equal(await run([out, "--lock", lockPath]), 1);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
