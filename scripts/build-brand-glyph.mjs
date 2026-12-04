import { readFile, writeFile } from 'node:fs/promises';

// The editable small-glyph SVG is canonical. Emit a deterministic vector PDF that
// AppKit can load directly, without a browser, font, rasterizer or new dependency.
const source = new URL('../src/RecollectApp/Resources/Brand/MenuGlyph.svg', import.meta.url);
const target = new URL('../src/RecollectApp/Resources/Brand/MenuGlyph.pdf', import.meta.url);
const svg = await readFile(source, 'utf8');
const attribute = (text, name) => {
  const match = text.match(new RegExp(`\\b${name}="([^"]+)"`));
  if (!match) throw new Error(`Missing glyph attribute ${name}`);
  return match[1];
};
const [x, y, width, height] = attribute(svg, 'viewBox').split(/\s+/).map(Number);
if (![x, y, width, height].every(Number.isFinite) || width <= 0 || height <= 0) throw new Error('Invalid glyph framing');
const shapes = [...svg.matchAll(/<(path|ellipse)\b([^>]+)\/>/g)];
if (shapes.filter(s => s[1] === 'path').length !== 6 || shapes.filter(s => s[1] === 'ellipse').length !== 5) {
  throw new Error('The accepted template requires six ribbon paths and five unequal nodes');
}
const scale = 16 / Math.max(width, height);
const tx = 1 + (16 - width * scale) / 2 - x * scale;
const ty = 1 + (16 - height * scale) / 2 + (y + height) * scale;
const commands = [`${scale} 0 0 ${-scale} ${tx} ${ty} cm`, '0 g'];
for (const [, type, attrs] of shapes) {
  if (type === 'path') {
    const tokens = attribute(attrs, 'd').match(/[A-Za-z]|[-+]?(?:\d*\.\d+|\d+\.?)/g);
    for (let i = 0; i < tokens.length;) {
      const operation = tokens[i++];
      const count = { M: 2, L: 2, C: 6, Z: 0 }[operation];
      if (count === undefined) throw new Error(`Unsupported template path operation ${operation}`);
      const values = tokens.slice(i, i + count);
      if (values.length !== count || !values.every(v => Number.isFinite(Number(v)))) throw new Error('Invalid glyph coordinate');
      i += count;
      commands.push([...values, { M: 'm', L: 'l', C: 'c', Z: 'h' }[operation]].join(' '));
    }
    commands.push('f');
  } else {
    const [cx, cy, rx, ry] = ['cx', 'cy', 'rx', 'ry'].map(name => Number(attribute(attrs, name)));
    if (![cx, cy, rx, ry].every(Number.isFinite) || rx <= 0 || ry <= 0) throw new Error('Invalid glyph ellipse');
    const k = 0.5522847498307936;
    commands.push(`${cx + rx} ${cy} m`,
      `${cx + rx} ${cy + k * ry} ${cx + k * rx} ${cy + ry} ${cx} ${cy + ry} c`,
      `${cx - k * rx} ${cy + ry} ${cx - rx} ${cy + k * ry} ${cx - rx} ${cy} c`,
      `${cx - rx} ${cy - k * ry} ${cx - k * rx} ${cy - ry} ${cx} ${cy - ry} c`,
      `${cx + k * rx} ${cy - ry} ${cx + rx} ${cy - k * ry} ${cx + rx} ${cy} c`, 'h f');
  }
}
const stream = commands.join('\n');
const objects = ['<< /Type /Catalog /Pages 2 0 R >>', '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
  '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 18 18] /Resources << >> /Contents 4 0 R >>',
  `<< /Length ${Buffer.byteLength(stream)} >>\nstream\n${stream}\nendstream`];
let result = '%PDF-1.4\n';
const offsets = [];
for (const [i, object] of objects.entries()) {
  offsets.push(Buffer.byteLength(result));
  result += `${i + 1} 0 obj\n${object}\nendobj\n`;
}
const xref = Buffer.byteLength(result);
result += `xref\n0 5\n0000000000 65535 f \n${offsets.map(n => `${String(n).padStart(10, '0')} 00000 n \n`).join('')}`;
result += `trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
if (process.argv.includes('--check')) {
  if (!Buffer.from(result).equals(await readFile(target))) throw new Error('Menu glyph PDF is stale. Run npm run build.');
  console.log('Native menu glyph matches its editable vector source.');
} else {
  await writeFile(target, result);
  console.log('Built native menu glyph from the accepted vector geometry.');
}
