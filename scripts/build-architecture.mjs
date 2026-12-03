import { readFile, writeFile, readdir, access } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { components, lenses, diagramTitles } from '../src/architecture/content.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const docs = path.join(root, 'docs');
const diagrams = {};
for (const file of (await readdir(path.join(docs, 'diagrams'))).filter(f => f.endsWith('.mmd')).sort()) {
  diagrams[file.slice(0, -4)] = await readFile(path.join(docs, 'diagrams', file), 'utf8');
}
for (const lens of Object.values(lenses)) {
  await access(path.join(docs, lens.page));
  for (const component of components) {
    const topic = lens.topics[component.id];
    if (!topic) throw new Error(`${lens.label}: missing ${component.id}`);
    for (const id of [...topic.diagrams, lens.overview]) {
      if (!diagrams[id] || !diagramTitles[id]) throw new Error(`Unmapped diagram: ${id}`);
    }
    for (const source of topic.sources) {
      if (!/^https:\/\//.test(source.href)) await access(path.resolve(docs, source.href));
    }
  }
}
await access(path.join(docs, 'vendor', 'mermaid.min.js'));
const template = await readFile(path.join(root, 'src/architecture/template.html'), 'utf8');
const data = JSON.stringify({ components, lenses, diagrams, diagramTitles }).replaceAll('<', '\\u003c');
// Pin the source-review date so identical source inputs produce identical output.
const output = template.replace('__BUILD_DATE__', '2026-12-02').replace('__ARCHITECTURE_DATA__', () => data);
const destination = path.join(docs, 'ARCHITECTURE.html');
if (process.argv.includes('--check')) {
  if (await readFile(destination, 'utf8') !== output) throw new Error('Explorer is stale; run node scripts/build-architecture.mjs');
  console.log(`Explorer matches source: ${Object.keys(lenses).length} application lenses, ${Object.keys(lenses).length * components.length} component drilldowns, ${Object.keys(diagrams).length} Mermaid sources.`);
} else {
  await writeFile(destination, output);
  console.log('Built docs/ARCHITECTURE.html from local content, template and Mermaid sources.');
}
