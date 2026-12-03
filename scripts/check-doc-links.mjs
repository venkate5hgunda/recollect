import { readFile, readdir, stat } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const docs = path.join(root, 'docs');
const errors = [];
let checked = 0;
const slug = heading => heading.toLowerCase().replace(/[^\p{L}\p{N}\s_-]/gu, '').trim().replace(/\s/g, '-');
const localOnly = target => ['docs/local', '.local'].some(folder => {
  const relative = path.relative(path.join(root, folder), target);
  return relative === '' || (!relative.startsWith('..') && !path.isAbsolute(relative));
});

async function check(file) {
  const content = await readFile(file, 'utf8');
  const links = file.endsWith('.md')
    ? [...content.matchAll(/\[[^\]]*\]\(([^\s)]+)(?:\s+"[^"]*")?\)/g)].map(m => m[1])
    : [...content.matchAll(/<a\b[^>]*\bhref="([^"]+)"/g)].map(m => m[1]);
  for (const link of links) {
    if (/^[a-z]+:/i.test(link)) continue;
    const [pathname, hash] = link.split('#');
    const target = pathname ? path.resolve(path.dirname(file), decodeURIComponent(pathname)) : file;
    try {
      if (localOnly(target)) throw new Error('public documentation depends on local-only research');
      const info = await stat(target);
      if (hash && info.isFile() && target.endsWith('.md')) {
        const text = await readFile(target, 'utf8');
        const anchors = [...text.matchAll(/\bid="([^"]+)"/g)].map(m => m[1]);
        anchors.push(...[...text.matchAll(/^#{1,6}\s+(.+)$/gm)].map(m => slug(m[1])));
        if (!anchors.includes(hash)) throw new Error('missing heading/anchor');
      }
      checked++;
    } catch (error) { errors.push(path.relative(root, file) + ': ' + link + ' — ' + error.message); }
  }
}

async function visit(folder) {
  for (const entry of await readdir(folder, { withFileTypes: true })) {
    const file = path.join(folder, entry.name);
    if (localOnly(file)) continue;
    if (entry.isDirectory()) await visit(file);
    else if (entry.name.endsWith('.md') || entry.name === 'ARCHITECTURE.html') await check(file);
  }
}
await visit(docs);
for (const file of ['README.md', 'CONTRIBUTING.md', 'AGENTS.md', 'SECURITY.md']) await check(path.join(root, file));
if (errors.length) throw new Error(errors.join('\n'));
console.log(`${checked} relative documentation links resolve, including Markdown anchors.`);
