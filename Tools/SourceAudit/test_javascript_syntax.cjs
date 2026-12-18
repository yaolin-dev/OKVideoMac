'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const script = path.join(__dirname, '../../OKVideoMac/macOS/OKVideoMac/Resources/JavaScriptSyntax/inspect-javascript-spider.cjs');
const { inspect } = require(script);

test('recognizes real SDK imports and the default class', () => {
    const result = inspect("import {Spider} from 'cat\\u0076od'; export default class extends Spider {}");
    assert.equal(result.usesCatVod, true);
    assert.equal(result.defaultExportKind, 'ClassDeclaration');
    assert.deepEqual(result.staticImports, ['catvod']);
    assert.deepEqual(result.dynamicImports, []);
});

test('comments, strings and regular expressions do not select another runtime', () => {
    const result = inspect(`// import {Spider} from 'catvod';
        const text = "import('catvod')", pattern = /import.*catvod/;
        export default { home(){ return text + pattern; } };`);
    assert.equal(result.usesCatVod, false);
    assert.deepEqual(result.imports, []);
    assert.equal(result.defaultExportKind, 'ObjectExpression');
});

test('older sloppy global scripts remain parseable', () => {
    const result = inspect("with({value:1}) { var output=value; } var rule={title:'fixture'};");
    assert.equal(result.sourceType, 'script');
    assert.equal(result.usesCatVod, false);
});

test('reexports and constant dynamic imports are reported without executing them', () => {
    const result = inspect("export {default} from './entry.js'; export * from './helpers.js'; " +
        "const a=import('cat'+'vod'), b=import(`./${'dynamic'}.js`), c=import(computeURL());");
    assert.deepEqual([...result.staticImports].sort(), ['./entry.js', './helpers.js']);
    assert.deepEqual([...result.dynamicImports].sort(), ['./dynamic.js', 'catvod']);
    assert.equal(result.usesCatVod, true);
    assert.equal(result.computedImports, true);
});

test('provider top-level side effects never run', () => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'okvideo-parser-'));
    try {
        const marker = path.join(folder, 'provider-ran');
        const source = `require('node:fs').writeFileSync(${JSON.stringify(marker)}, 'unexpected'); while(true){};`;
        inspect(source);
        assert.equal(fs.existsSync(marker), false);
    } finally { fs.rmSync(folder, { recursive: true }); }
});

test('syntax failures are explicit and do not echo source content', () => {
    const source = 'export default class { home( } /* provider-specific-text */';
    assert.throws(() => inspect(source), error => error.message === 'JavaScript syntax could not be parsed' && error.line === 1);
});

test('source limit counts UTF-8 bytes', () => {
    assert.throws(() => inspect('😀'.repeat(1310721)), /source exceeds/);
});

test('CLI accepts source on stdin and returns only structured inspection data', () => {
    const result = spawnSync(process.execPath, [script], {
        input: "import {net} from 'catvod'; export default class {};", encoding: 'utf8', timeout: 3000
    });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stderr, '');
    assert.equal(JSON.parse(result.stdout).usesCatVod, true);
});
