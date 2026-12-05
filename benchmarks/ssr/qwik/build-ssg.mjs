import fs from 'fs';
import { renderStatic } from './server/entry.ssr.js';

for (const [count, out] of [[1, './dist/index.html'], [3, './dist/n3.html'], [5, './dist/n5.html'], [10, './dist/n10.html']]) {
  const res = await renderStatic(count);
  fs.writeFileSync(out, res.html);
  console.log(`Wrote Qwik SSG ${out}:`, res.html.length, 'bytes');
}
