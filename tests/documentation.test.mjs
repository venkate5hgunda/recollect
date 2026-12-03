import assert from 'node:assert/strict';
import { cp, mkdir, mkdtemp, readFile, rm, unlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const root = fileURLToPath(new URL('../', import.meta.url));
const run = (cwd, script, ...args) => spawnSync(process.execPath, [script, ...args], {
  cwd, encoding: 'utf8', env: process.env
});
const success = result => assert.equal(result.status, 0, result.stdout + result.stderr);

async function checkout(t) {
  const directory = await mkdtemp(path.join(tmpdir(), 'recollect-docs-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  // An export deliberately excludes local reference clones and scratch data.
  for (const entry of ['docs', 'src', 'scripts', 'tests', 'resources', 'Package.swift', 'Package.resolved', 'README.md', 'CONTRIBUTING.md', 'AGENTS.md', 'SECURITY.md', 'LICENSE', 'NOTICE']) {
    await cp(path.join(root, entry), path.join(directory, entry), {
      recursive: true, filter: source => !source.endsWith('.DS_Store') &&
        source !== path.join(root, 'docs/local')
    });
  }
  return directory;
}

test('a clean export builds deterministically and resolves its documentation links', async t => {
  const cwd = await checkout(t);
  const before = await readFile(path.join(cwd, 'docs/ARCHITECTURE.html'), 'utf8');
  success(run(cwd, 'scripts/build-architecture.mjs'));
  assert.equal(await readFile(path.join(cwd, 'docs/ARCHITECTURE.html'), 'utf8'), before);
  success(run(cwd, 'scripts/build-architecture.mjs', '--check'));
  success(run(cwd, 'scripts/check-doc-links.mjs'));
});

test('freshness check rejects stale output and the real generator repairs it', async t => {
  const cwd = await checkout(t);
  await writeFile(path.join(cwd, 'docs/ARCHITECTURE.html'), '<p>stale output</p>');
  const stale = run(cwd, 'scripts/build-architecture.mjs', '--check');
  assert.notEqual(stale.status, 0);
  assert.match(stale.stderr, /Explorer is stale/);
  success(run(cwd, 'scripts/build-architecture.mjs'));
  success(run(cwd, 'scripts/build-architecture.mjs', '--check'));
});

test('missing diagram and broken Markdown anchor fail validation', async t => {
  const cwd = await checkout(t);
  await unlink(path.join(cwd, 'docs/diagrams/recollect-model-layer.mmd'));
  const missing = run(cwd, 'scripts/build-architecture.mjs');
  assert.notEqual(missing.status, 0);
  assert.match(missing.stderr, /Unmapped diagram: recollect-model-layer/);
  await writeFile(path.join(cwd, 'docs/broken-link.md'), '[Missing](recollect.md#nonexistent-heading)\n');
  const broken = run(cwd, 'scripts/check-doc-links.mjs');
  assert.notEqual(broken.status, 0);
  assert.match(broken.stderr, /missing heading\/anchor/);
});

test('local-only research is neither checked nor embedded in public output', async t => {
  const cwd = await checkout(t);
  await mkdir(path.join(cwd, 'docs/local'));
  await writeFile(path.join(cwd, 'docs/local/private.md'), '[Local investigation](missing-file.md)\nLOCAL_ONLY_RESEARCH_MARKER');
  success(run(cwd, 'scripts/check-doc-links.mjs'));
  success(run(cwd, 'scripts/build-architecture.mjs'));
  assert.doesNotMatch(await readFile(path.join(cwd, 'docs/ARCHITECTURE.html'), 'utf8'), /LOCAL_ONLY_RESEARCH_MARKER/);
  await writeFile(path.join(cwd, 'docs/accidental-reference.md'), '[Research](local/private.md)');
  const leaked = run(cwd, 'scripts/check-doc-links.mjs');
  assert.notEqual(leaked.status, 0);
  assert.match(leaked.stderr, /public documentation depends on local-only research/);
});

test('generated explorer embeds the full source model with correct release boundaries', async () => {
  const html = await readFile(path.join(root, 'docs/ARCHITECTURE.html'), 'utf8');
  const match = html.match(/<script id="architecture-data" type="application\/json">([\s\S]*?)<\/script>/);
  assert.ok(match, 'offline data is embedded, not fetched');
  const data = JSON.parse(match[1]);
  assert.deepEqual(Object.keys(data.lenses), ['recollect']);
  assert.equal(data.components.length, 9);
  assert.equal(Object.keys(data.diagrams).length, 9);
  assert.equal(data.lenses.recollect.label, 'Recollect');
  assert.match(html, /Capture everything\. Recall anything\./);
  assert.match(JSON.stringify(data.lenses.recollect.topics.models), /post-v1/i);
  for (const [id, source] of Object.entries(data.diagrams)) {
    assert.equal(source, await readFile(path.join(root, `docs/diagrams/${id}.mmd`), 'utf8'));
    assert.ok(data.diagramTitles[id], `title for ${id}`);
  }
  for (const lens of Object.values(data.lenses)) {
    for (const component of data.components) {
      const topic = lens.topics[component.id];
      assert.ok(topic, `${lens.label}/${component.id}`);
      assert.ok(topic.sources.length, 'inspectable source evidence');
      for (const source of topic.sources) {
        assert.doesNotMatch(source.href, /\.\.\/(AutoDoc|LokalBot)\//);
        if (source.href.startsWith('https://github.com/')) {
          assert.match(source.href, /\/(blob|tree)\/[a-f0-9]{40}\//, 'commit-pinned source evidence');
        }
      }
    }
  }
  assert.doesNotMatch(html, /https?:\/\/[^"']+\.js["']/);
  assert.doesNotMatch(html, /AutoDoc|LokalBot|CaptureMann|autodoc-|lokalbot-|comparison-matrix/);
  const runtime = await readFile(path.join(root, 'docs/vendor/mermaid.min.js'));
  assert.equal(createHash('sha256').update(runtime).digest('hex'),
    '61b335a46df05a7ce1c98378f60e5f3e77a7fb608a1056997e8a649304a936d6',
    'update the pin, notices and browser checks together when changing the runtime');
});

test('owned license declarations use AGPL-3.0-only and preserve third-party notices', async () => {
  const metadata = JSON.parse(await readFile(path.join(root, 'package.json'), 'utf8'));
  const license = await readFile(path.join(root, 'LICENSE'), 'utf8');
  const readme = await readFile(path.join(root, 'README.md'), 'utf8');
  const notice = await readFile(path.join(root, 'NOTICE'), 'utf8');
  const instructions = await readFile(path.join(root, 'AGENTS.md'), 'utf8');
  const contributing = await readFile(path.join(root, 'CONTRIBUTING.md'), 'utf8');
  const info = await readFile(path.join(root, 'resources/macos/Info.plist'), 'utf8');
  const credits = await readFile(path.join(root, 'resources/macos/Credits.html'), 'utf8');
  const build = await readFile(path.join(root, 'scripts/build-macos.sh'), 'utf8');
  assert.equal(metadata.license, 'AGPL-3.0-only');
  // Unmodified SPDX license-list-data text/AGPL-3.0-only.txt; do not abridge legal terms.
  assert.equal(createHash('sha256').update(license).digest('hex'),
    'd8a6cc31abc16b6748c7a21f21611f5a1ec33f67d22ca23d7da1c19b95496bee');
  assert.match(license, /^\s*GNU AFFERO GENERAL PUBLIC LICENSE\n\s*Version 3, 19 November 2007/);
  assert.match(license, /13\. Remote Network Interaction/);
  assert.match(license, /15\. Disclaimer of Warranty/);
  assert.match(license, /END OF TERMS AND CONDITIONS/);
  assert.match(notice, /Copyright \(c\) 2026 Venkatesh Gunda/);
  assert.match(notice, /version 3 only \(SPDX-License-Identifier: AGPL-3\.0-only\)/);
  assert.match(readme, /\[AGPL-3\.0-only licensed\]\(LICENSE\)/);
  assert.match(instructions, /use AGPL-3\.0-only/);
  assert.match(contributing, /does not revoke permissions/);
  assert.match(info, /AGPL-3\.0-only/);
  assert.match(credits, /AGPL-3\.0-only/);
  assert.match(credits, /no warranty/);
  assert.match(credits, /https:\/\/github\.com\/venkate5hgunda\/recollect/);
  assert.match(build, /cp LICENSE NOTICE resources\/macos\/GRDB\.LICENSE/);
  assert.match(build, /cp resources\/macos\/Credits\.html/);
  for (const file of ['docs/vendor/mermaid.LICENSE', 'resources/macos/GRDB.LICENSE']) {
    assert.match(await readFile(path.join(root, file), 'utf8'), /Permission is hereby granted, free of charge/);
  }
  assert.match(notice, /third-party material retains its original license notices/);
  assert.doesNotMatch(readme, /pending owner confirmation|UNLICENSED/);
});

test('one application exposes settings-driven scope without variant feature gates', async () => {
  const html = await readFile(path.join(root, 'docs/ARCHITECTURE.html'), 'utf8');
  const data = JSON.parse(html.match(/<script id="architecture-data" type="application\/json">([\s\S]*?)<\/script>/)[1]);
  const app = data.lenses.recollect;
  assert.match(app.description, /One Recollect app/);
  assert.match(app.topics.policy.title, /One app, settings/);
  assert.match(app.topics.admission.title, /configured scope/);
  assert.match(JSON.stringify(app.topics.admission), /Out-of-scope/);
  assert.match(JSON.stringify(app.topics.retrieval), /Keyword and hybrid retrieval/);
  assert.match(JSON.stringify(app.topics.models), /post-v1/i);
  assert.doesNotMatch(JSON.stringify(app), /\bedition\b|Work only|\bWork:|\bPersonal:|two build profiles|work spans|non-work/i);
  for (const source of Object.values(data.diagrams)) {
    assert.doesNotMatch(source, /\bedition\b|Work only|\bWork:|\bPersonal:|two build profiles|work spans|non-work/i);
  }
  assert.match(data.diagrams['recollect-data-model'], /string settings_revision/);
  assert.match(data.diagrams['recollect-ambient'], /CLS --> ELIGIBLE --> KEEP/);
  assert.match(data.diagrams['recollect-ambient'], /CLS --> OUT --> DEL/);
  assert.match(data.diagrams['recollect-ambient'], /MIX -->\|unresolved spans\| REV/);
  assert.match(data.diagrams['recollect-ambient'], /CLS --> REST --> Q/);
  assert.match(JSON.stringify(app.topics.policy), /enqueue, execution, retry\/resume, retrieval, publishing, restore and eviction/);
});
