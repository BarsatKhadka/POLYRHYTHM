# PE-Chip `.pasm` -- VS Code extension (D8 editor support)

Syntax highlighting for the PE-Chip protocol-emulator assembly DSL (`.pasm`)
plus **inline schedulability diagnostics**: as you type, the extension runs the
`pec certify` A2 certificate on the buffer and squiggles the offending line when
a program is not timely (or when it fails to assemble).

## What it provides

1. **Syntax highlighting** (TextMate grammar, `syntaxes/pasm.tmLanguage.json`):
   - mnemonics `LOAD SET SHIFT SETC BRNZ BRPIN WAITPIN SETM SAMPLE TSTAMP`
     -> `keyword.control`
   - `#` line comments -> `comment.line.number-sign`
   - decimal and `0x..` hex numbers -> `constant.numeric`
   - registers: pins `p0..`, counters `c0..`, config `cfg0..` -> `variable.other.register.*` / `support.type.register.cfg`
   - labels `name:` -> `entity.name.function.label`
   - mode / edge / value words (`DRIVE HIZ RELEASE rising falling HIGH LOW Z`) -> `constant.language`
   - the `chain` flag -> `storage.modifier`
2. **Inline certifier errors** (language server, `server.js` using
   `vscode-languageserver`): on open/change it certifies the current (even
   unsaved) buffer by shelling to `pec certify` and turns the result into a
   diagnostic:
   - an **A2 REJECT** -> one `Error` on the first appointment-bearing
     instruction, with the certifier's `A2 VIOLATED ...` line and worst-case
     slack in the message;
   - an **assemble/parse error** -> one `Error` on the exact line `pec`
     reports (`line N: ...`);
   - a **PASS** -> no diagnostics.

   The server prefers the prebuilt native binary
   `<workspaceRoot>/_build/default/tools/pec/pec.exe`, and otherwise falls back
   to `dune exec ./tools/pec/pec.exe -- certify <file>` (needs the opam env on
   `PATH`). You can also pin a binary with the `pechipPasm.pecPath` setting.

## Install

The extension lives in-tree and is unpackaged. Two ways to use it:

- **F5 debug (Extension Development Host):** open `editors/vscode/` in VS Code
  and press `F5`. This launches a second VS Code window with the extension
  loaded; open any `.pasm` file (e.g. `tools/pec/examples/uart.pasm`).
- **Install from a package:** build a `.vsix` and install it:
  ```sh
  cd editors/vscode
  npm install
  npx @vscode/vsce package          # produces pechip-pasm-0.1.0.vsix
  code --install-extension pechip-pasm-0.1.0.vsix
  ```

For diagnostics to work, the `pec` tool must be buildable/present: build it once
with `dune build tools/pec/pec.exe` from the repo root (the prebuilt
`_build/default/tools/pec/pec.exe` is what the server auto-detects).

## Validation (headless -- what was actually tested here)

Run from `editors/vscode/`:

```sh
npm install
npm test
```

- `test/tokenize.test.js` asserts the grammar is valid JSON and uses the same
  `vscode-textmate` + `vscode-oniguruma` engine VS Code itself uses to tokenize
  `test/fixtures/sample.pasm`, checking the scope assigned to each token kind
  (mnemonic/comment/number/register/label/modifier/constant).
- `test/diagnostics.test.js` unit-tests `server.js`'s pure
  `diagnosticsFromCertify` mapping: a REJECT certificate -> one `Error` on the
  first appointment line with the A2 message; a PASS -> none; a parse error ->
  the exact reported line. It also runs the **real** `pec certify` on
  `test/fixtures/unschedulable.pasm` end-to-end when the binary is available.

## Honest scope

The grammar highlighting and the certifier-to-diagnostic mapping were validated
**headlessly** -- by the tokenizer test (the exact TextMate engine VS Code uses)
and the server-logic tests (including a real `pec certify` run) -- **not** by a
running VS Code instance, which is not available in this environment. The
interactive pieces that still need a live editor to confirm are purely the glue:
that `extension.js` activates on `.pasm` and that the `vscode-languageclient`
transport delivers `server.js`'s diagnostics to the editor's Problems panel. The
grammar, the server, and their logic are complete and test-backed; the
end-to-end "squiggle appears in the editor" step is the only part not exercised
here.
