'use strict';

const fs = require('fs');
const path = require('path');
const assert = require('assert');
const auto = require('../auto-patch.cjs');
const lib = require('../patch-lib.js');

const fixture = fs.readFileSync(path.join(__dirname, 'fixtures', 'minimal-renderer.js'), 'utf8');
assert.strictEqual(auto.helperPrefix(fixture), 'ZT');
assert.strictEqual(lib.analyzePatch(fixture).helperPrefix, 'ZT');

// Builds that predate the helper sentinel must still be removable.
const legacy = lib.buildPatch(fixture).replace(`${auto.HELPER_SENTINEL}\n`, '');
assert(!legacy.includes(auto.HELPER_SENTINEL));
assert.strictEqual(lib.removePatch(legacy), fixture, 'legacy helper layout must be exactly reversible');

// A bundle that already owns some of the helper names keeps them untouched.
const busy = `function ZTN() {}\nconst ZTP = 1;\n${fixture}`;
assert.strictEqual(auto.helperPrefix(busy), 'ZQ');
const analysis = lib.analyzePatch(busy);
assert.strictEqual(analysis.compatible, true);
assert.strictEqual(analysis.helperPrefix, 'ZQ');
for (const componentFile of ['./renderer-component.txt', './renderer-direct-component.txt']) {
  const patched = lib.buildPatch(busy, { componentFile });
  auto.parse(patched);
  assert(patched.includes('function ZTN() {}') && patched.includes('const ZTP = 1;'), 'bundle code must be left alone');
  assert(patched.includes('function ZQN(value)') && patched.includes('(0,$.jsx)(ZQP,{workspacePath:'), 'helper must move to the free prefix');
  assert(!patched.includes('function ZTN(value)') && !patched.includes('(0,$.jsx)(ZTP,'), 'no helper may reuse a taken name');
  assert.strictEqual(lib.removePatch(patched), busy, 'renamed helper must be exactly reversible');
}

// With every prefix taken the bundle is reported as not safely patchable.
const prefixes = ['ZT', 'ZQ', 'ZR', 'ZV', 'ZW', 'ZY', 'ZZ', 'QT', 'QS', 'QV', 'TK', 'TV'];
const exhausted = `${busy}\nvar ${prefixes.map(prefix => `${prefix}A`).join(' = 0, ')} = 0;\n`;
const exhaustedAnalysis = lib.analyzePatch(exhausted);
assert.strictEqual(exhaustedAnalysis.compatible, false);
assert.match(exhaustedAnalysis.error, /prefix/);
assert.throws(() => lib.buildPatch(exhausted), /prefix/);

console.log('helper name collision tests passed');
