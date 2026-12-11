# QML LSP configuration: how it differs from the other servers

Written 2026-12-11. Describes the state of the config at commit d594f66.

QML is the only language in this config with a custom stack. Every other server
is one process plus a settings table.

## The baseline pattern

`lua/configs/lspconfig.lua:21-379`. Each server is one table with `cmd`,
`filetypes`, `root_markers`, and sometimes `settings` or `init_options`. Only
two servers hold any logic:

- `ts_ls`: rename and show-references handlers.
- `eslint`: formatting turned off, because conform owns it.

Root detection uses a static marker list. Diagnostics, hover and completion are
all stock.

## What QML does differently

### 1. Two servers on one filetype, with capabilities split between them

- `qmlls` (`/usr/bin/qmlls6`) keeps diagnostics, definitions and hover.
- `qml-language-server` (third-party Go server, knows Quickshell) keeps
  completion.

Each server has the other's features removed:

- `qmlls` drops `completionProvider` and `semanticTokensProvider`
  (`lspconfig.lua:221-225`).
- The Go server drops `definitionProvider`, `inlayHintProvider` and both
  diagnostic handlers (`lspconfig.lua:246-252`).

No other server in this config has capabilities removed.

### 2. A function for `root_dir` instead of `root_markers`

`qml_root` (`lspconfig.lua:146-177`) prefers `shell.qml`, then `qmldir` or
`CMakeLists.txt`. It refuses the shared `.git` root in multi-shell monorepos,
because that root floods completion with components from other shells.

Every other server uses a static marker list.

### 3. Diagnostics filtered at the config level

`drop_uncreatable` and `qmlls_handlers` (`lspconfig.lua:182-200`) remove
`[uncreatable-type]` from both `textDocument/publishDiagnostics` and
`textDocument/diagnostic`. Quickshell's QML plugins are statically linked into
the Quickshell binary, so qmlls cannot load them to check that the types are
creatable.

QML is the only language that filters server output.

### 4. A completion layer in front of the server

`lua/configs/qml.lua`, 963 lines, wired into blink at
`lua/plugins/lang/blink.lua`:

- `transform_items` rescores and deduplicates items, applies a penalty to
  components from other workspaces, and excludes heavy modules.
- Accepting a Class expands to `Type { … }` with required-property stubs. The
  stubs come from `.qmltypes` files, parsed by `parse_qmltypes_required`.
- `<CR>` and `<C-y>` are rebound to insert a missing `import` line after accept.
- QML-only fuzzy rules: `max_typos = 0`, a custom prefix sort, and `max_items`
  raised to 400.

### 5. A replacement hover UI

`lua/qml_docs.lua`, 1681 lines:

- `K` in a QML buffer calls `qml_docs.toggle()` instead of
  `vim.lsp.buf.hover` (`mappings.lua:52-62`).
- It asks both servers, rejects stub answers with `is_stub()`, and falls back to
  markdown generated from local Qt `.qch` files and Quickshell mirrors by
  `scripts/qch2md.py` and `scripts/qs2md.py`.
- It has its own float and side-drawer views, card and raw styles, and about
  twelve `vim.g.qml_docs_*` options set in `lua/options.lua`.

### 6. Formatter pinned by absolute path

conform uses `/usr/lib/qt6/bin/qmlformat`, because `PATH` resolves to the Qt5
build (`conform.lua:30-32`). `ghostty` is the only other server with a pinned
binary.

## Note

I read the config only. I did not start Neovim. I did not check that `qmlls6`,
`qml-language-server` or the generated `qml-docs` data are present on the Arch
machine.

The split-capability design depends on both servers attaching. If one server
fails to start, the features it owns are lost. There is no fallback.
