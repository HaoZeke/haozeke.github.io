import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmdirSync, unlinkSync, writeFileSync, copyFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import test from "node:test";

const script = new URL("../scripts/fetch-csl-styles.sh", import.meta.url).pathname;
const resolver = new URL("../setup/resolve-csl.py", import.meta.url).pathname;

// A commit hook that runs these tests exports caller-repository variables.
const {
  GIT_DIR,
  GIT_WORK_TREE,
  GIT_IMPLICIT_WORK_TREE,
  GIT_INDEX_FILE,
  GIT_COMMON_DIR,
  GIT_OBJECT_DIRECTORY,
  GIT_ALTERNATE_OBJECT_DIRECTORIES,
  GIT_QUARANTINE_PATH,
  GIT_GRAFT_FILE,
  GIT_SHALLOW_FILE,
  GIT_NO_REPLACE_OBJECTS,
  GIT_REPLACE_REF_BASE,
  GIT_PREFIX,
  ...outside
} = process.env;

function git(cwd, args) {
  const run = spawnSync("git", ["-C", cwd, ...args], {
    encoding: "utf8",
    env: {
      ...outside,
      GIT_AUTHOR_NAME: "Fixture",
      GIT_AUTHOR_EMAIL: "fixture@example.invalid",
      GIT_COMMITTER_NAME: "Fixture",
      GIT_COMMITTER_EMAIL: "fixture@example.invalid",
    },
  });
  assert.equal(run.status, 0, run.stderr);
  return run.stdout.trim();
}

function cached(dest, files) {
  mkdirSync(dest, { recursive: true });
  git(dest, ["init", "-q"]);
  for (const [name, body] of Object.entries(files)) {
    const path = join(dest, name);
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, body);
  }
  git(dest, ["add", "."]);
  git(dest, ["commit", "-q", "-m", "pin"]);
  git(dest, ["remote", "add", "origin", join(dest, "missing-origin")]);
  return git(dest, ["rev-parse", "HEAD"]);
}

test("a cached CSL checkout gets back a deleted pinned file", () => {
  const site = mkdtempSync(join(tmpdir(), "csl-cache-"));
  mkdirSync(join(site, "scripts"), { recursive: true });
  mkdirSync(join(site, "setup"), { recursive: true });
  copyFileSync(script, join(site, "scripts", "fetch-csl-styles.sh"));
  const styles = join(site, "setup", ".csl-styles");
  const locales = join(site, "setup", ".csl-locales");
  const stylesPin = cached(styles, {
    "apa.csl": "apa\n",
    "dependent/publizistik.csl": "publizistik\n",
  });
  const localesPin = cached(locales, {
    "locales-en-US.xml": "en\n",
    "locales-de-DE.xml": "de\n",
    "locales-fr-FR.xml": "fr\n",
  });
  writeFileSync(join(site, "setup", "csl-styles.pin"), stylesPin + "\n");
  writeFileSync(join(site, "setup", "csl-locales.pin"), localesPin + "\n");
  unlinkSync(join(styles, "dependent", "publizistik.csl"));
  unlinkSync(join(locales, "locales-fr-FR.xml"));
  const run = spawnSync("sh", [join(site, "scripts", "fetch-csl-styles.sh")], {
    encoding: "utf8",
    env: { ...process.env, GIT_ALLOW_PROTOCOL: "file" },
  });
  assert.equal(run.status, 0, run.stderr);
  assert.equal(existsSync(join(styles, "dependent", "publizistik.csl")), true);
  assert.equal(readFileSync(join(styles, "dependent", "publizistik.csl"), "utf8"), "publizistik\n");
  assert.equal(existsSync(join(locales, "locales-fr-FR.xml")), true);
  assert.equal(readFileSync(join(locales, "locales-fr-FR.xml"), "utf8"), "fr\n");
});

test("a cached pin restores a deleted sentinel without fetching", () => {
  const site = mkdtempSync(join(tmpdir(), "csl-sentinel-"));
  mkdirSync(join(site, "scripts"), { recursive: true });
  mkdirSync(join(site, "setup"), { recursive: true });
  copyFileSync(script, join(site, "scripts", "fetch-csl-styles.sh"));
  const styles = join(site, "setup", ".csl-styles");
  const locales = join(site, "setup", ".csl-locales");
  const stylesPin = cached(styles, {
    "apa.csl": "apa\n",
    "dependent/publizistik.csl": "publizistik\n",
  });
  const localesPin = cached(locales, {
    "locales-en-US.xml": "en\n",
    "locales-de-DE.xml": "de\n",
    "locales-fr-FR.xml": "fr\n",
  });
  writeFileSync(join(site, "setup", "csl-styles.pin"), stylesPin + "\n");
  writeFileSync(join(site, "setup", "csl-locales.pin"), localesPin + "\n");
  const cases = [
    [join(styles, "apa.csl"), "apa\n"],
    [join(styles, "dependent", "publizistik.csl"), "publizistik\n", join(styles, "dependent")],
    [join(locales, "locales-en-US.xml"), "en\n"],
    [join(locales, "locales-de-DE.xml"), "de\n"],
  ];
  for (const [path, body, dir] of cases) {
    unlinkSync(path);
    if (dir) rmdirSync(dir);
    const run = spawnSync("sh", [join(site, "scripts", "fetch-csl-styles.sh")], {
      encoding: "utf8",
      env: { ...process.env, GIT_ALLOW_PROTOCOL: "file" },
    });
    assert.equal(run.status, 0, run.stderr);
    assert.equal(readFileSync(path, "utf8"), body);
    assert.doesNotMatch(run.stderr, /checking out/);
  }
  writeFileSync(join(styles, "apa.csl"), "changed\n");
  writeFileSync(join(locales, "locales-en-US.xml"), "changed\n");
  const changed = spawnSync("sh", [join(site, "scripts", "fetch-csl-styles.sh")], {
    encoding: "utf8",
    env: { ...process.env, GIT_ALLOW_PROTOCOL: "file" },
  });
  assert.equal(changed.status, 0, changed.stderr);
  assert.equal(readFileSync(join(styles, "apa.csl"), "utf8"), "apa\n");
  assert.equal(readFileSync(join(locales, "locales-en-US.xml"), "utf8"), "en\n");
  assert.doesNotMatch(changed.stderr, /checking out/);
});

test("an exported index file does not reach the CSL checkouts", () => {
  const site = mkdtempSync(join(tmpdir(), "csl-index-"));
  mkdirSync(join(site, "scripts"), { recursive: true });
  mkdirSync(join(site, "setup"), { recursive: true });
  copyFileSync(script, join(site, "scripts", "fetch-csl-styles.sh"));
  git(site, ["init", "-q"]);
  git(site, ["add", "scripts"]);
  const stylesPin = cached(join(site, "setup", ".csl-styles"), {
    "apa.csl": "apa\n",
    "dependent/publizistik.csl": "publizistik\n",
  });
  const localesPin = cached(join(site, "setup", ".csl-locales"), {
    "locales-en-US.xml": "en\n",
    "locales-de-DE.xml": "de\n",
    "locales-fr-FR.xml": "fr\n",
  });
  writeFileSync(join(site, "setup", "csl-styles.pin"), stylesPin + "\n");
  writeFileSync(join(site, "setup", "csl-locales.pin"), localesPin + "\n");
  const run = spawnSync("sh", [join(site, "scripts", "fetch-csl-styles.sh")], {
    encoding: "utf8",
    env: {
      ...process.env,
      GIT_ALLOW_PROTOCOL: "file",
      GIT_INDEX_FILE: join(site, ".git", "index"),
    },
  });
  assert.equal(run.status, 0, run.stderr);
  assert.doesNotMatch(run.stderr, /restoring/);
  assert.equal(git(site, ["ls-files"]), "scripts/fetch-csl-styles.sh");
});

test("a caller's common dir or object dir does not redirect the CSL checkout", () => {
  const site = mkdtempSync(join(tmpdir(), "csl-common-"));
  mkdirSync(join(site, "scripts"), { recursive: true });
  mkdirSync(join(site, "setup"), { recursive: true });
  copyFileSync(script, join(site, "scripts", "fetch-csl-styles.sh"));
  git(site, ["init", "-q"]);
  git(site, ["add", "scripts"]);
  const styles = join(site, "setup", ".csl-styles");
  const stylesPin = cached(styles, {
    "apa.csl": "apa\n",
    "dependent/publizistik.csl": "publizistik\n",
  });
  const localesPin = cached(join(site, "setup", ".csl-locales"), {
    "locales-en-US.xml": "en\n",
    "locales-de-DE.xml": "de\n",
    "locales-fr-FR.xml": "fr\n",
  });
  writeFileSync(join(site, "setup", "csl-styles.pin"), stylesPin + "\n");
  writeFileSync(join(site, "setup", "csl-locales.pin"), localesPin + "\n");
  const apa = join(styles, "apa.csl");
  const leaks = [
    ["GIT_COMMON_DIR", join(site, ".git")],
    ["GIT_OBJECT_DIRECTORY", join(site, ".git", "objects")],
    ["GIT_ALTERNATE_OBJECT_DIRECTORIES", join(site, ".git", "objects")],
    ["GIT_GRAFT_FILE", join(site, ".git", "info", "grafts")],
    ["GIT_REPLACE_REF_BASE", "refs/heads/"],
  ];
  mkdirSync(join(site, ".git", "info"), { recursive: true });
  writeFileSync(join(site, ".git", "info", "grafts"), stylesPin + "\n");
  for (const [key, value] of leaks) {
    writeFileSync(apa, "changed\n");
    const run = spawnSync("sh", [join(site, "scripts", "fetch-csl-styles.sh")], {
      encoding: "utf8",
      env: {
        ...process.env,
        GIT_ALLOW_PROTOCOL: "file",
        [key]: value,
      },
    });
    assert.equal(run.status, 0, `${key}\n${run.stderr}`);
    assert.match(run.stderr, /restoring/);
    assert.doesNotMatch(run.stderr, /grafts is deprecated|bad replace ref/);
    assert.equal(readFileSync(apa, "utf8"), "apa\n");
    assert.equal(git(site, ["ls-files"]), "scripts/fetch-csl-styles.sh");
  }
});

test("GIT_QUARANTINE_PATH does not block a fresh CSL checkout", () => {
  const base = mkdtempSync(join(tmpdir(), "csl-quarantine-"));
  const stylesUp = join(base, "styles-up");
  const localesUp = join(base, "locales-up");
  const stylesPin = cached(stylesUp, {
    "apa.csl": "apa\n",
    "dependent/publizistik.csl": "publizistik\n",
  });
  const localesPin = cached(localesUp, {
    "locales-en-US.xml": "en\n",
    "locales-de-DE.xml": "de\n",
  });
  const site = join(base, "site");
  mkdirSync(join(site, "scripts"), { recursive: true });
  mkdirSync(join(site, "setup"), { recursive: true });
  const localScript = readFileSync(script, "utf8")
    .replace("https://github.com/citation-style-language/styles.git", stylesUp)
    .replace("https://github.com/citation-style-language/locales.git", localesUp);
  writeFileSync(join(site, "scripts", "fetch-csl-styles.sh"), localScript);
  writeFileSync(join(site, "setup", "csl-styles.pin"), stylesPin + "\n");
  writeFileSync(join(site, "setup", "csl-locales.pin"), localesPin + "\n");
  const quarantine = join(base, "quarantine");
  mkdirSync(quarantine, { recursive: true });
  const run = spawnSync("sh", [join(site, "scripts", "fetch-csl-styles.sh")], {
    encoding: "utf8",
    env: {
      ...outside,
      GIT_ALLOW_PROTOCOL: "file",
      GIT_QUARANTINE_PATH: quarantine,
    },
  });
  assert.equal(run.status, 0, run.stderr);
  assert.equal(readFileSync(join(site, "setup", ".csl-styles", "apa.csl"), "utf8"), "apa\n");
  assert.equal(readFileSync(join(site, "setup", ".csl-locales", "locales-de-DE.xml"), "utf8"), "de\n");
});

test("resolve-csl.py ignores caller git environment variables", () => {
  const site = mkdtempSync(join(tmpdir(), "csl-resolve-env-"));
  mkdirSync(join(site, "setup"), { recursive: true });
  mkdirSync(join(site, "content-org", "biblio", "csl"), { recursive: true });
  copyFileSync(resolver, join(site, "setup", "resolve-csl.py"));
  git(site, ["init", "-q"]);
  git(site, ["add", "setup"]);
  git(site, ["commit", "-q", "-m", "site"]);
  const styles = join(site, "setup", ".csl-styles");
  const stylesPin = cached(styles, {
    "apa.csl": "<style xmlns=\"http://purl.org/net/xbiblio/csl\"/>\n",
  });
  writeFileSync(join(site, "setup", "csl-styles.pin"), stylesPin + "\n");
  const expected = realpathSync(join(styles, "apa.csl"));
  const leaks = [
    ["GIT_DIR", join(site, ".git")],
    ["GIT_WORK_TREE", site],
    ["GIT_INDEX_FILE", join(site, ".git", "index")],
    ["GIT_COMMON_DIR", join(site, ".git")],
    ["GIT_OBJECT_DIRECTORY", join(site, ".git", "objects")],
    ["GIT_ALTERNATE_OBJECT_DIRECTORIES", join(site, ".git", "objects")],
    ["GIT_QUARANTINE_PATH", join(site, ".git", "objects")],
  ];
  for (const [key, value] of leaks) {
    const run = spawnSync("python3", [join(site, "setup", "resolve-csl.py"), "apa"], {
      encoding: "utf8",
      env: {
        ...outside,
        [key]: value,
      },
    });
    assert.equal(run.status, 0, `${key}\n${run.stderr}`);
    assert.equal(run.stdout.trim(), expected);
  }
});
