#!/usr/bin/env node
// Fetches a pinned same-origin reader sync adapter bundle into static/reader-sync-wasm
// and verifies each file's byte length and SHA-256 digest against reader-sync-adapter.lock.json.

import { createHash } from "node:crypto";
import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { join, resolve } from "node:path";
import { parseArgs } from "node:util";

const USAGE = `Usage: node scripts/fetch-reader-sync-adapter.ts [folder] [options]

Fetch the pinned same-origin reader sync adapter files named in a lock file and
verify every file's exact byte length and SHA-256 checksum before placing it.

Options:
  --lock <file>    Path to lock file (default: reader-sync-adapter.lock.json)
  --allow-http     Permit http:// loopback sources (for local tests only)
  -h, --help       Show this help message

The default destination is static/reader-sync-wasm. Leave it out of Git.`;

const TIMEOUT_MS = 60_000;
const ATTEMPTS = 3;
const SAFE_FILE_NAME = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;
const HEX_SHA256 = /^[0-9a-f]{64}$/;

interface LockedFile {
  sha256: string;
  bytes: number;
}

interface AdapterLock {
  source: string;
  files: Record<string, LockedFile>;
}

interface CommandOptions {
  folder: string;
  lockFile: string;
  allowHttp: boolean;
}

export function readOptions(argv: string[]): CommandOptions | undefined {
  const { values, positionals } = parseArgs({
    args: argv,
    allowPositionals: true,
    options: {
      lock: { type: "string", default: "reader-sync-adapter.lock.json" },
      "allow-http": { type: "boolean", default: false },
      help: { type: "boolean", short: "h" },
    },
  });
  if (values.help) return undefined;
  const [folder = "static/reader-sync-wasm", extra] = positionals;
  if (extra !== undefined) {
    throw new Error(`Unexpected positional argument: ${extra}`);
  }
  return {
    folder: resolve(folder),
    lockFile: resolve(values.lock),
    allowHttp: values["allow-http"],
  };
}

function validateLock(raw: unknown, allowHttp: boolean): AdapterLock {
  if (typeof raw !== "object" || raw === null) {
    throw new Error("Lock file must contain a JSON object");
  }
  const obj = raw as Record<string, unknown>;
  if (typeof obj.source !== "string" || obj.source.trim().length === 0) {
    throw new Error("Lock file must define a non-empty source URL");
  }
  const parsed = new URL(obj.source);
  const isLoopbackHttp =
    allowHttp &&
    parsed.protocol === "http:" &&
    (parsed.hostname === "127.0.0.1" || parsed.hostname === "::1" || parsed.hostname === "localhost");
  if (parsed.protocol !== "https:" && !isLoopbackHttp) {
    throw new Error(`Adapter source must use https:// (got ${parsed.protocol})`);
  }
  const source = parsed.href.replace(/\/*$/, "/");

  if (typeof obj.files !== "object" || obj.files === null || Array.isArray(obj.files)) {
    throw new Error("Lock file must define a files map");
  }
  const entries = Object.entries(obj.files as Record<string, unknown>);
  if (entries.length === 0) {
    throw new Error("Lock file must list at least one file");
  }

  const files: Record<string, LockedFile> = {};
  for (const [name, entry] of entries) {
    if (!SAFE_FILE_NAME.test(name) || name.includes("..")) {
      throw new Error(`Unsafe file name in lock file: ${name}`);
    }
    if (typeof entry !== "object" || entry === null) {
      throw new Error(`Invalid lock entry for ${name}`);
    }
    const record = entry as Record<string, unknown>;
    if (typeof record.sha256 !== "string" || !HEX_SHA256.test(record.sha256)) {
      throw new Error(`Invalid sha256 digest for ${name}`);
    }
    if (
      typeof record.bytes !== "number" ||
      !Number.isInteger(record.bytes) ||
      record.bytes <= 0
    ) {
      throw new Error(`Invalid byte count for ${name}`);
    }
    files[name] = { sha256: record.sha256, bytes: record.bytes };
  }
  return { source, files };
}

function sha256Hex(data: Buffer): string {
  return createHash("sha256").update(data).digest("hex");
}

function isVerifiedOnDisk(path: string, expected: LockedFile): boolean {
  if (!existsSync(path)) return false;
  const stats = statSync(path, { throwIfNoEntry: false });
  if (!stats?.isFile() || stats.size !== expected.bytes) return false;
  return sha256Hex(readFileSync(path)) === expected.sha256;
}

async function download(url: string): Promise<Buffer> {
  let lastError: unknown;
  for (let attempt = 1; attempt <= ATTEMPTS; attempt += 1) {
    try {
      const response = await fetch(url, { signal: AbortSignal.timeout(TIMEOUT_MS) });
      if (response.ok) return Buffer.from(await response.arrayBuffer());
      lastError = new Error(`HTTP ${response.status}`);
      if (response.status < 500) break;
    } catch (error) {
      lastError = error;
    }
  }
  const reason = lastError instanceof Error ? lastError.message : String(lastError);
  throw new Error(`Failed to download ${url}: ${reason}`);
}

function writeAtomically(dest: string, data: Buffer): void {
  const tmp = `${dest}.${process.pid}.part`;
  rmSync(tmp, { force: true });
  writeFileSync(tmp, data, { mode: 0o644 });
  renameSync(tmp, dest);
}

export async function fetchAdapter({ folder, lockFile, allowHttp }: CommandOptions): Promise<number> {
  try {
    const raw = JSON.parse(readFileSync(lockFile, "utf8")) as unknown;
    const lock = validateLock(raw, allowHttp);
    mkdirSync(folder, { recursive: true });

    let fetched = 0;
    let cached = 0;
    let totalBytes = 0;

    for (const [name, expected] of Object.entries(lock.files)) {
      const target = join(folder, name);
      if (isVerifiedOnDisk(target, expected)) {
        cached += 1;
        totalBytes += expected.bytes;
        continue;
      }
      const data = await download(`${lock.source}${name}`);
      if (data.length !== expected.bytes) {
        throw new Error(
          `Byte length mismatch for ${name}: expected ${expected.bytes}, got ${data.length}`,
        );
      }
      const actualSha = sha256Hex(data);
      if (actualSha !== expected.sha256) {
        throw new Error(
          `SHA-256 mismatch for ${name}: expected ${expected.sha256}, got ${actualSha}`,
        );
      }
      writeAtomically(target, data);
      fetched += 1;
      totalBytes += data.length;
    }

    const wanted = new Set(Object.keys(lock.files));
    for (const existing of readdirSync(folder)) {
      if (!wanted.has(existing)) {
        rmSync(join(folder, existing), { recursive: true, force: true });
      }
    }

    console.log(
      `reader-sync adapter: ${fetched} fetched, ${cached} cached, ${(totalBytes / 1024).toFixed(1)} KiB in ${folder}`,
    );
    return 0;
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    console.error(`fetch-reader-sync-adapter: ${message}`);
    return 1;
  }
}

export async function run(argv = process.argv.slice(2)): Promise<number> {
  let options: CommandOptions | undefined;
  try {
    options = readOptions(argv);
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    console.error(`fetch-reader-sync-adapter: ${message}`);
    return 2;
  }
  if (!options) {
    console.log(USAGE);
    return 0;
  }
  return fetchAdapter(options);
}

const isEntrypoint =
  process.argv[1] !== undefined && resolve(process.argv[1]) === resolve(new URL(import.meta.url).pathname);

if (isEntrypoint) {
  process.exitCode = await run();
}
