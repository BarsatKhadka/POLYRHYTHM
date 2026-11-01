// extension.js -- VS Code activation: starts the .pasm language server so that
// `pec certify` diagnostics show up inline. The grammar (syntax highlighting)
// is purely declarative via package.json `contributes` and needs no code here.
//
// NOTE: `vscode` and `vscode-languageclient` are only resolvable inside a
// running VS Code extension host -- this file is never loaded by the headless
// npm tests (those exercise server.js + the TextMate grammar directly).

'use strict';

const path = require('path');
const { workspace } = require('vscode');
const { LanguageClient, TransportKind } = require('vscode-languageclient/node');

let client;

function activate(context) {
  const serverModule = context.asAbsolutePath('server.js');

  const serverOptions = {
    run: { module: serverModule, transport: TransportKind.ipc },
    debug: { module: serverModule, transport: TransportKind.ipc },
  };

  const clientOptions = {
    documentSelector: [{ scheme: 'file', language: 'pasm' }],
    initializationOptions: {
      pecPath: workspace.getConfiguration('pechipPasm').get('pecPath') || '',
    },
    synchronize: {
      configurationSection: 'pechipPasm',
    },
  };

  client = new LanguageClient(
    'pechipPasm',
    'PE-Chip pasm language server',
    serverOptions,
    clientOptions
  );

  client.start();
  context.subscriptions.push({ dispose: () => client && client.stop() });
}

function deactivate() {
  return client ? client.stop() : undefined;
}

module.exports = { activate, deactivate };
