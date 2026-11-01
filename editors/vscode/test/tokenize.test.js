// tokenize.test.js -- headless validation of the TextMate grammar.
//
//   (a) the grammar file is valid JSON;
//   (b) vscode-textmate + vscode-oniguruma tokenize a real .pasm sample and
//       assign the expected scopes to mnemonics, comments, numbers, labels,
//       registers and modifiers.
//
// This is the honest stand-in for "colours show up in VS Code": VS Code uses
// exactly these two libraries to drive .tmLanguage highlighting, so if the
// scopes are right here they are right in the editor.

'use strict';

const fs = require('fs');
const path = require('path');
const assert = require('assert');
const vsctm = require('vscode-textmate');
const oniguruma = require('vscode-oniguruma');

const grammarPath = path.join(__dirname, '..', 'syntaxes', 'pasm.tmLanguage.json');

function loadOniguruma() {
  const wasmPath = path.join(path.dirname(require.resolve('vscode-oniguruma')), 'onig.wasm');
  const wasmBin = fs.readFileSync(wasmPath).buffer;
  return oniguruma.loadWASM(wasmBin).then(() => ({
    createOnigScanner: (patterns) => new oniguruma.OnigScanner(patterns),
    createOnigString: (s) => new oniguruma.OnigString(s),
  }));
}

function scopesFor(tokens, snippet, line) {
  // return the scope list for the first token whose text === snippet
  for (const t of tokens) {
    const text = line.slice(t.startIndex, t.endIndex);
    if (text === snippet) return t.scopes;
  }
  return null;
}

function hasScope(scopes, prefix) {
  return !!scopes && scopes.some((s) => s.startsWith(prefix));
}

async function main() {
  // (a) valid JSON
  const raw = fs.readFileSync(grammarPath, 'utf8');
  const parsed = JSON.parse(raw);
  assert.strictEqual(parsed.scopeName, 'source.pasm', 'grammar scopeName must be source.pasm');
  console.log('OK  grammar is valid JSON (scopeName=source.pasm)');

  // (b) tokenize
  const registry = new vsctm.Registry({
    onigLib: loadOniguruma(),
    loadGrammar: async (scopeName) => {
      if (scopeName === 'source.pasm') return vsctm.parseRawGrammar(raw, grammarPath);
      return null;
    },
  });

  const grammar = await registry.loadGrammar('source.pasm');
  assert.ok(grammar, 'grammar failed to load');

  const samplePath = path.join(__dirname, 'fixtures', 'sample.pasm');
  const lines = fs.readFileSync(samplePath, 'utf8').split(/\r?\n/);

  let ruleStack = vsctm.INITIAL;
  // line index -> tokenization result, so we can assert specific lines
  const tokenizedByLine = [];
  for (const line of lines) {
    const r = grammar.tokenizeLine(line, ruleStack);
    tokenizedByLine.push({ line, tokens: r.tokens });
    ruleStack = r.ruleStack;
  }

  const byText = (lineIdx, text) => {
    const entry = tokenizedByLine[lineIdx];
    return scopesFor(entry.tokens, text, entry.line);
  };

  // helper: find the line index containing an exact leading token
  const lineOf = (needle) => lines.findIndex((l) => l.trimStart().startsWith(needle));

  const checks = [
    // [lineContains, snippet, expected scope prefix, label]
    ['LOAD 0x55', 'LOAD', 'keyword.control', 'mnemonic LOAD -> keyword'],
    ['LOAD 0x55', '0x55', 'constant.numeric.hex', 'hex 0x55 -> numeric.hex'],
    ['SETC c0, 7', 'c0', 'variable.other.register.counter', 'c0 -> counter register'],
    ['SETC c0, 7', '7', 'constant.numeric.decimal', 'decimal 7 -> numeric.decimal'],
    ['SET  p0, 0, 434', 'p0', 'variable.other.register.pin', 'p0 -> pin register'],
    ['SET  p0, 0, 434', '434', 'constant.numeric.decimal', '434 -> numeric.decimal'],
    ['SET  cfg1 3', 'cfg1', 'support.type.register.cfg', 'cfg1 -> cfg register'],
    ['SHIFT p1, 10 chain', 'chain', 'storage.modifier', 'chain -> modifier'],
    ['SETM 0x3C DRIVE', 'DRIVE', 'constant.language', 'DRIVE -> constant.language'],
    ['TSTAMP p6, falling', 'falling', 'constant.language', 'falling -> constant.language'],
    ['TSTAMP p6, falling', 'TSTAMP', 'keyword.control', 'TSTAMP -> keyword'],
  ];

  let failures = 0;
  for (const [lineContains, snippet, prefix, label] of checks) {
    const idx = lines.findIndex((l) => l.includes(lineContains));
    assert.ok(idx >= 0, 'sample is missing a line containing: ' + lineContains);
    const scopes = byText(idx, snippet);
    if (hasScope(scopes, prefix)) {
      console.log('OK  ' + label);
    } else {
      failures++;
      console.error('FAIL ' + label + '  got scopes: ' + JSON.stringify(scopes));
    }
  }

  // comment: the '#' run should carry a comment scope. Grab the comment token.
  {
    const idx = lineOf('LOAD 0x55');
    const entry = tokenizedByLine[idx];
    const commentTok = entry.tokens.find((t) =>
      hasScope(t.scopes, 'comment.line')
    );
    if (commentTok) {
      console.log('OK  trailing # ... -> comment.line');
    } else {
      failures++;
      console.error('FAIL comment scope not found on LOAD line');
    }
  }

  // label: `start:` -> the identifier gets entity.name.* label scope.
  {
    const idx = lines.findIndex((l) => l.trim() === 'start:');
    assert.ok(idx >= 0, 'sample missing a `start:` label line');
    const scopes = byText(idx, 'start');
    if (hasScope(scopes, 'entity.name')) {
      console.log('OK  label start: -> entity.name label');
    } else {
      failures++;
      console.error('FAIL label scope not found, got: ' + JSON.stringify(scopes));
    }
  }

  // print a small token dump for one representative line (evidence in the log)
  {
    const idx = lines.findIndex((l) => l.includes('SET  p0, 0, 434'));
    console.log('\n--- token dump: ' + JSON.stringify(lines[idx]) + ' ---');
    for (const t of tokenizedByLine[idx].tokens) {
      const text = lines[idx].slice(t.startIndex, t.endIndex);
      if (text.trim() === '') continue;
      console.log('  ' + JSON.stringify(text).padEnd(8) + ' -> ' + t.scopes.join(', '));
    }
  }

  if (failures) {
    console.error('\n' + failures + ' tokenize assertion(s) FAILED');
    process.exit(1);
  }
  console.log('\ntokenize.test.js: all grammar assertions passed');
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
