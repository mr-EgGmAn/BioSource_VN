import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import vm from 'node:vm';

const pagePath = join(process.cwd(), 'interface', 'BioSource_VN_final.html');
const html = readFileSync(pagePath, 'utf8');

test('marketplace declares a mobile viewport and responsive layouts', () => {
  assert.match(html, /<meta\s+name="viewport"\s+content="width=device-width,\s*initial-scale=1\.0"/i);
  assert.match(html, /\blg:flex-row\b/);
  assert.match(html, /\bmd:grid-cols-2\b/);
});

test('inline JavaScript parses before deployment', () => {
  const inlineScripts = [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)]
    .filter(([, attributes]) => !/\bsrc\s*=/.test(attributes));

  assert.ok(inlineScripts.length > 0, 'expected at least one inline application script');
  for (const [, , source] of inlineScripts) {
    assert.doesNotThrow(() => new vm.Script(source), 'inline JavaScript must be syntactically valid');
  }
});

test('CoA intake does not advertise automated extraction', () => {
  assert.match(html, /thông tin được nhập thủ công/i);
  assert.doesNotMatch(html, /AI\s+(?:sẽ\s+)?tự động trích xuất/i);
});
