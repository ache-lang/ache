# Ache for Visual Studio Code

Syntax highlighting, snippets, and language-server support for the
Ache language (`.ache` files).

## Status

Early, install-from-source only; not published on the Marketplace.

## What it provides

- Syntax highlighting for keywords, types, strings (invalid escapes
  are flagged), numbers, comments, and operators.
- Line-comment toggling (`//`), bracket matching and auto-closing,
  indentation rules.
- Snippets for `fn`, `struct`, `enum`, `match`, loops, and bindings.
- Diagnostics, hover, document symbols, and formatting from
  `tools/ache-lsp`, the language server in this repository.

It does not provide completion, go-to-definition, references,
rename, code actions, semantic tokens, or debugging; the server
does not implement them.

## Requirements

- Visual Studio Code 1.85 or newer.
- For the language server: Python 3 and a checkout of this
  repository (the extension finds `tools/ache-lsp` in the
  workspace), or an `ache-lsp` executable on your `PATH`.
  Highlighting and snippets need neither.

## Install from source

1. Clone the repository.
2. Package the extension:

   ```sh
   cd editors/vscode
   npx @vscode/vsce package
   code --install-extension ache-0.1.0.vsix
   ```

   Or use the Extensions view's "Install from VSIX..." command.
3. Open an `.ache` file. Inside the Ache repository the server is
   found automatically; elsewhere set `ache.lsp.path`.

For development, open `editors/vscode` in VS Code and press F5
(Extension Development Host).

## Settings

| Setting | Default | Effect |
| --- | --- | --- |
| `ache.lsp.enabled` | `true` | Start the language server. Off keeps highlighting and snippets only. |
| `ache.lsp.path` | `""` | Server path. Empty auto-discovers `tools/ache-lsp` in the workspace, then `ache-lsp` on `PATH`. Supports `${workspaceFolder}` and `~/`. |
| `ache.lsp.args` | `[]` | Extra server arguments. The current server takes none. |
| `ache.lsp.trace.server` | `"off"` | Log server traffic to the "Ache Language Server" output channel. |

The command **Ache: Restart Language Server** restarts the server.
In an untrusted workspace the server does not start; highlighting
and snippets still work.

## Limits

- Highlighting is lexical (a TextMate grammar), not semantic: it
  can color invalid code as if valid and the reverse in edge cases.
- Strings are single-line in Ache; highlighting reflects that, and
  the only valid escapes are `\n`, `\t`, `\r`, `\\`, and `\"`.
- One server per window, rooted at the first workspace folder.
- Formatting returns no edits when the formatter refuses a file
  instead of guessing.

## Development

Layout: `package.json` (manifest), `extension.js` (a dependency-free
LSP client), `syntaxes/` (grammar), `language-configuration.json`,
`snippets/`, and `test/` (grammar fixtures and the
scope-assertion manifest).

The grammar tests are `tests/grammarcheck.ache` in the repository
root, built over `std/json.ache` and `std/regex.ache`; they run as
part of the repository test suite (`tests/run.sh`).
Inspect the package contents with `npx @vscode/vsce ls` before
sharing a `.vsix`.

## License

MIT OR Apache-2.0. The license texts are in
[LICENSE-MIT](https://github.com/ache-lang/ache/blob/main/LICENSE-MIT)
and
[LICENSE-APACHE](https://github.com/ache-lang/ache/blob/main/LICENSE-APACHE).
