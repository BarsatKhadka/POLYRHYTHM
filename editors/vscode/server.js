// server.js -- PE-Chip .pasm language server.
//
// On open/change it runs `pec certify` on the (current, possibly unsaved) buffer
// and turns the A2 schedulability certificate's REJECT -- or an assemble/parse
// error -- into an inline diagnostic squiggle.
//
// The certify invocation prefers a prebuilt native binary
//   <repoRoot>/_build/default/tools/pec/pec.exe
// and otherwise falls back to `dune exec ./tools/pec/pec.exe -- certify <file>`.
//
// The pure mapping (runCertify / diagnosticsFromCertify / firstAppointmentLine)
// is exported so it can be unit-tested headlessly, without a running VS Code.

'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

// DiagnosticSeverity values are the stable LSP numeric codes; mirrored here so
// the pure functions carry no hard dependency on a running language server.
const Severity = { Error: 1, Warning: 2, Information: 3, Hint: 4 };

// ------------------------------------------------------------------ locating pec

function findRepoRoot(startDir) {
  let dir = startDir;
  for (let i = 0; i < 64 && dir; i++) {
    if (
      fs.existsSync(path.join(dir, 'dune-project')) &&
      fs.existsSync(path.join(dir, 'tools', 'pec'))
    ) {
      return dir;
    }
    const parent = path.dirname(dir);
    if (parent === dir) break;
    dir = parent;
  }
  return null;
}

function findPec(repoRoot, explicitPath) {
  if (explicitPath && fs.existsSync(explicitPath)) {
    return { cmd: explicitPath, args: [], cwd: repoRoot || path.dirname(explicitPath) };
  }
  if (!repoRoot) return null;
  const exe = path.join(repoRoot, '_build', 'default', 'tools', 'pec', 'pec.exe');
  if (fs.existsSync(exe)) return { cmd: exe, args: [], cwd: repoRoot };
  // Fall back to building/running through dune (requires the opam env on PATH).
  return { cmd: 'dune', args: ['exec', './tools/pec/pec.exe', '--'], cwd: repoRoot };
}

// Run `pec certify <filePath>`. Returns { stdout, stderr, code, unavailable }.
function runCertify(filePath, opts) {
  opts = opts || {};
  const repoRoot = findRepoRoot(opts.repoRootHint || path.dirname(filePath));
  const pec = findPec(repoRoot, opts.pecPath);
  if (!pec) {
    return { stdout: '', stderr: 'pec executable not found (no repo root)', code: 127, unavailable: true };
  }
  const res = spawnSync(pec.cmd, pec.args.concat(['certify', filePath]), {
    cwd: pec.cwd,
    encoding: 'utf8',
    timeout: 15000,
  });
  if (res.error) {
    return { stdout: res.stdout || '', stderr: String(res.error), code: 127, unavailable: true };
  }
  return {
    stdout: res.stdout || '',
    stderr: res.stderr || '',
    code: res.status == null ? 1 : res.status,
  };
}

// ------------------------------------------------------------------ source scan

// A "appointment" (deadline-bearing instruction) is the first SET (non-cfg),
// SHIFT, SAMPLE or SETM; it establishes the timing baseline the certificate
// checks, so an A2 REJECT is anchored here. Returns a 0-based line index.
function firstAppointmentLine(docText) {
  const lines = String(docText).split(/\r?\n/);
  let firstInstr = null;
  for (let i = 0; i < lines.length; i++) {
    let l = lines[i];
    const h = l.indexOf('#');
    if (h >= 0) l = l.slice(0, h);
    let toks = l.replace(/[,\t\r]/g, ' ').split(' ').filter(Boolean);
    while (toks.length && toks[0].endsWith(':')) toks = toks.slice(1); // drop leading labels
    if (!toks.length) continue;
    if (firstInstr === null) firstInstr = i;
    const m = toks[0].toUpperCase();
    const isAppointment =
      m === 'SHIFT' ||
      m === 'SAMPLE' ||
      m === 'SETM' ||
      (m === 'SET' && !(toks[1] && toks[1].toLowerCase().startsWith('cfg')));
    if (isAppointment) return i;
  }
  return firstInstr === null ? 0 : firstInstr;
}

function mkDiag(line, docText, message) {
  const lines = String(docText).split(/\r?\n/);
  const text = lines[line] !== undefined ? lines[line] : '';
  const leading = text.length - text.replace(/^\s+/, '').length;
  const startChar = Math.max(0, leading);
  const endChar = text.length > startChar ? text.length : startChar + 1;
  return {
    severity: Severity.Error,
    source: 'pec certify',
    range: {
      start: { line, character: startChar },
      end: { line, character: endChar },
    },
    message,
  };
}

// Map a `pec certify` result + buffer text to LSP diagnostics. Pure + testable.
function diagnosticsFromCertify(certify, docText) {
  const diags = [];
  const stderr = certify.stderr || '';
  const combined = (certify.stdout || '') + '\n' + stderr;

  // 1. assemble / parse error -> exact reported line (1-based in the message).
  const pe = /line\s+(\d+):\s*(.+)/.exec(stderr);
  if (pe && /pec:|expected|unknown|bad |missing|duplicate/i.test(stderr)) {
    const ln = Math.max(0, parseInt(pe[1], 10) - 1);
    diags.push(mkDiag(ln, docText, 'pec: assemble error: ' + pe[2].trim()));
    return diags;
  }

  // 2. schedulability REJECT -> anchored at the first appointment instruction.
  if (/REJECT/.test(combined)) {
    const parts = [];
    const viol = /A2 VIOLATED:[^\n]*/.exec(combined);
    const slack = /worst-case runway slack[^\n]*/.exec(combined);
    if (viol) parts.push(viol[0].trim());
    if (slack) parts.push(slack[0].trim());
    parts.push('REJECT: schedulability certificate failed (A2 not timely).');
    const ln = firstAppointmentLine(docText);
    diags.push(mkDiag(ln, docText, parts.join('\n')));
  }
  return diags;
}

// ------------------------------------------------------------------ LSP wiring

function uriToPath(uri) {
  if (!uri) return null;
  if (uri.startsWith('file://')) {
    try {
      return require('url').fileURLToPath(uri);
    } catch (e) {
      return decodeURIComponent(uri.replace(/^file:\/\//, ''));
    }
  }
  return uri;
}

function startServer() {
  const {
    createConnection,
    TextDocuments,
    ProposedFeatures,
    TextDocumentSyncKind,
  } = require('vscode-languageserver/node');
  const { TextDocument } = require('vscode-languageserver-textdocument');

  const connection = createConnection(ProposedFeatures.all);
  const documents = new TextDocuments(TextDocument);

  let workspaceRoot = null;
  let pecPath = '';

  connection.onInitialize((params) => {
    if (params.rootUri) workspaceRoot = uriToPath(params.rootUri);
    else if (params.workspaceFolders && params.workspaceFolders[0]) {
      workspaceRoot = uriToPath(params.workspaceFolders[0].uri);
    }
    const opts = params.initializationOptions || {};
    if (opts.pecPath) pecPath = opts.pecPath;
    return { capabilities: { textDocumentSync: TextDocumentSyncKind.Full } };
  });

  connection.onDidChangeConfiguration((change) => {
    const cfg = change && change.settings && change.settings.pechipPasm;
    if (cfg && typeof cfg.pecPath === 'string') pecPath = cfg.pecPath;
    documents.all().forEach(validate);
  });

  function validate(doc) {
    const text = doc.getText();
    const tmp = path.join(
      os.tmpdir(),
      'pec-lsp-' + process.pid + '-' + Math.random().toString(36).slice(2) + '.pasm'
    );
    let certify;
    try {
      fs.writeFileSync(tmp, text);
      const docPath = uriToPath(doc.uri);
      certify = runCertify(tmp, {
        repoRootHint: workspaceRoot || (docPath ? path.dirname(docPath) : process.cwd()),
        pecPath: pecPath,
      });
    } catch (e) {
      certify = { stdout: '', stderr: String(e), code: 127, unavailable: true };
    } finally {
      try { fs.unlinkSync(tmp); } catch (e) { /* ignore */ }
    }

    const diagnostics = certify.unavailable ? [] : diagnosticsFromCertify(certify, text);
    connection.sendDiagnostics({ uri: doc.uri, diagnostics });
  }

  documents.onDidOpen((e) => validate(e.document));
  documents.onDidChangeContent((e) => validate(e.document));
  documents.onDidClose((e) => connection.sendDiagnostics({ uri: e.document.uri, diagnostics: [] }));

  documents.listen(connection);
  connection.listen();
}

module.exports = {
  Severity,
  findRepoRoot,
  findPec,
  runCertify,
  firstAppointmentLine,
  diagnosticsFromCertify,
  startServer,
};

if (require.main === module) {
  startServer();
}
