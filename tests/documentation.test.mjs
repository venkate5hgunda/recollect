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
  for (const entry of ['docs', 'src', 'scripts', 'tests', 'README.md', 'CONTRIBUTING.md', 'AGENTS.md', 'SECURITY.md', 'LICENSE', 'NOTICE']) {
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
  assert.match(JSON.stringify(data.lenses.recollect.topics.capture.limits), /BKL-01 backlog:.*release timing are deferred/);
  assert.match(JSON.stringify(data.lenses.recollect.topics.retrieval.limits), /BKL-02 backlog:.*UI, MCP, CLI and GraphQL/);
  for (const component of ['capture', 'storage', 'retrieval']) {
    assert.ok(data.lenses.recollect.topics[component].sources.some(source => source.href === 'feature-backlog.md'));
  }
  const backlog = await readFile(path.join(root, 'docs/feature-backlog.md'), 'utf8');
  assert.match(backlog, /not implemented features or committed v1 scope/);
  assert.match(backlog, /what were the amazon products he viewed yesterday/);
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

test('owned license metadata and public notices consistently declare MIT', async () => {
  const metadata = JSON.parse(await readFile(path.join(root, 'package.json'), 'utf8'));
  const license = await readFile(path.join(root, 'LICENSE'), 'utf8');
  const readme = await readFile(path.join(root, 'README.md'), 'utf8');
  const notice = await readFile(path.join(root, 'NOTICE'), 'utf8');
  assert.equal(metadata.license, 'MIT');
  assert.match(license, /^MIT License\n/);
  assert.match(license, /Copyright \(c\) 2026 Venkatesh Gunda/);
  assert.match(license, /The above copyright notice and this permission notice shall be included/);
  assert.match(license, /THE SOFTWARE IS PROVIDED "AS IS"/);
  assert.match(readme, /\[MIT licensed\]\(LICENSE\)/);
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
