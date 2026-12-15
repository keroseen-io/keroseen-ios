// Parses KeroseenDiagnostics' items with keroseen's own schema (zod, strict):
// AppDiagnosticItem and AppDiagnosticsInput in packages/api/src/contracts/
// diagnostics.ts. Run by scripts/check-diagnostics-contract.sh with the
// keroseen repo's tsx: argv is the repo, then JSON files, each an item or a
// post ({ items: [...] }).
import { readFileSync } from 'node:fs';

const [repo, ...files] = process.argv.slice(2);
const { AppDiagnosticItem, AppDiagnosticsInput } = await import(`${repo}/packages/api/src/contracts/diagnostics.ts`);
let failed = 0;
let items = 0;
for (const file of files) {
  const json = JSON.parse(readFileSync(file, 'utf8'));
  const isPost = json && typeof json === 'object' && Object.keys(json).length === 1 && Array.isArray(json.items);
  if (isPost) {
    const post = AppDiagnosticsInput.safeParse(json);
    if (!post.success) { failed += 1; console.error(`✗ ${file}: ${JSON.stringify(post.error.issues)}`); }
  }
  for (const [i, item] of (isPost ? json.items : [json]).entries()) {
    items += 1;
    const r = AppDiagnosticItem.safeParse(item);
    if (!r.success) { failed += 1; console.error(`✗ ${file}${isPost ? ` item ${i}` : ''}: ${JSON.stringify(r.error.issues)}`); }
  }
}
if (failed) process.exit(1);
console.log(`✓ ${items} diagnostic items in ${files.length} files parse with the API's AppDiagnosticItem`);
