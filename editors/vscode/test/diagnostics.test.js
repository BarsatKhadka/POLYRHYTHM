// diagnostics.test.js -- headless validation of the certify->diagnostic logic.
//
// These exercise server.js's pure functions (no running VS Code / LSP needed):
//   1. diagnosticsFromCertify maps a REJECT certificate to one Error diagnostic
//      anchored on the first appointment instruction, carrying the A2 message.
//   2. a PASS certificate yields zero diagnostics.
//   3. an assemble/parse error maps to the exact reported source line.
//   4. (best-effort) running the real `pec certify` on the unschedulable
//      fixture reproduces (1) end to end, when the pec binary is available.

'use strict';

const fs = require('fs');
const path = require('path');
const assert = require('assert');
const server = require('../server.js');

const fixtures = path.join(__dirname, 'fixtures');
const unschedPath = path.join(fixtures, 'unschedulable.pasm');
const unschedText = fs.readFileSync(unschedPath, 'utf8');

// line index (0-based) of the first non-cfg appointment instruction
function expectedApptLine(text) {
  const lines = text.split(/\r?\n/);
  return lines.findIndex((l) => /^\s*SET\s+p0/i.test(l));
}

let failures = 0;
function check(name, cond, extra) {
  if (cond) {
    console.log('OK  ' + name);
  } else {
    failures++;
    console.error('FAIL ' + name + (extra ? '  ' + extra : ''));
  }
}

// ---- 1. REJECT (synthetic certify output -> deterministic, offline-safe) ----
{
  const certify = {
    stdout:
      '=== pec certify unschedulable.pasm ===\n' +
      '  A2 VIOLATED: an appointment is produced at clock 2 but its deadline is tick 1\n' +
      '  worst-case runway slack = -252 clocks\n' +
      '  REJECT: NOT timely\n',
    stderr: '',
    code: 1,
  };
  const diags = server.diagnosticsFromCertify(certify, unschedText);
  const want = expectedApptLine(unschedText);

  check('REJECT yields exactly one diagnostic', diags.length === 1, 'got ' + diags.length);
  const d = diags[0] || {};
  check('REJECT diagnostic severity is Error', d.severity === server.Severity.Error);
  check(
    'REJECT diagnostic anchored on first appointment line (' + want + ')',
    d.range && d.range.start.line === want,
    'got line ' + (d.range && d.range.start.line)
  );
  check(
    'REJECT message carries the A2 VIOLATED detail',
    /A2 VIOLATED/.test(d.message) && /REJECT/.test(d.message)
  );
  check(
    'REJECT message carries the worst-case slack',
    /worst-case runway slack = -252 clocks/.test(d.message)
  );
  console.log('    message: ' + JSON.stringify((d.message || '').replace(/\n/g, ' | ')));
}

// ---- 2. PASS -> no diagnostics ----
{
  const certify = {
    stdout:
      '=== pec certify uart.pasm ===\n' +
      '  worst-case runway slack = 432 clocks\n' +
      '  PASS: schedulable (A2 holds)\n',
    stderr: '',
    code: 0,
  };
  const diags = server.diagnosticsFromCertify(certify, 'LOAD 0x55\nSET p0, 0, 434\n');
  check('PASS yields no diagnostics', diags.length === 0, 'got ' + diags.length);
}

// ---- 3. assemble/parse error -> exact reported line ----
{
  const text = 'LOAD\nBADOP p0\n';
  const certify = {
    stdout: '',
    stderr: 'pec: /tmp/x.pasm: line 1: LOAD: missing operand (imm)\n',
    code: 1,
  };
  const diags = server.diagnosticsFromCertify(certify, text);
  check('parse error yields one diagnostic', diags.length === 1, 'got ' + diags.length);
  const d = diags[0] || {};
  check(
    'parse error anchored on reported line (1-based 1 -> index 0)',
    d.range && d.range.start.line === 0,
    'got ' + (d.range && d.range.start.line)
  );
  check('parse error message carries the pec message', /missing operand/.test(d.message || ''));
}

// ---- 4. end-to-end with the real pec binary (best-effort) ----
{
  const certify = server.runCertify(unschedPath, { repoRootHint: path.dirname(unschedPath) });
  if (certify.unavailable) {
    console.log(
      'SKIP end-to-end: pec executable not found/ runnable here (' +
        certify.stderr.split('\n')[0] +
        '). Pure-function checks above still validate the mapping.'
    );
  } else {
    console.log('    real certify exit=' + certify.code);
    const diags = server.diagnosticsFromCertify(certify, unschedText);
    const want = expectedApptLine(unschedText);
    check('[e2e] real REJECT yields a diagnostic', diags.length >= 1, 'got ' + diags.length);
    const d = diags[0] || {};
    check(
      '[e2e] real REJECT anchored on first appointment line (' + want + ')',
      d.range && d.range.start.line === want,
      'got ' + (d.range && d.range.start.line)
    );
    check('[e2e] real REJECT message has A2 VIOLATED', /A2 VIOLATED/.test(d.message || ''));
  }
}

if (failures) {
  console.error('\n' + failures + ' diagnostics assertion(s) FAILED');
  process.exit(1);
}
console.log('\ndiagnostics.test.js: all certify->diagnostic assertions passed');
