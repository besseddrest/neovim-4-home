# QML LSP setup: review

Written 2026-12-11. Reviews the state of the config at commit d594f66.

- `qml-lsp-config.md` describes how the setup is built.
- `qml-lsp-research.md` records the upstream research behind this review.

Two items carry a correction added on 2026-12-11, after further research. Each
correction is marked in place. They are the "one client for each shell" pitfall
and the document-symbols item.

## The premise is half correct

Arch's `qt6-doc` 6.12.1-1 ships both `.qch` archives and the unpacked qdoc HTML,
with `.index`, `.qhp` and `.tags` files for each module. The package holds 13,746
files and 479 MB. The file `/usr/share/doc/qt6/qtquick/qtquick.index` should
exist on the Arch machine. The documentation is not missing.

Two separate problems are being treated as one:

1. **Hover documentation.** The note at `lua/qml_docs.lua:2` says the qmlls Help
   plugin is missing on Arch. That is a property of how `qt6-declarative` was
   built, not of the documentation package. Qt's documentation says `docDir` is
   "not required in Qt 6.10 and later", so `--doc-dir` may now be unnecessary or
   may not be a valid option. Run `qmlls6 --help` and confirm that the option is
   still accepted.

2. **Missing type definitions.** This is an upstream regression, not an Arch
   packaging fault. Quickshell issue #1558 reports that on Qt 6.12.1 the
   top-level `quickshell-hyprland.qmltypes` is an empty `Module {}`, so
   `import Quickshell.Hyprland` fails qmllint completely. QTBUG-152042 is the
   same regression for `QtQuick.Controls`. The fix is planned for Qt 6.13.
   If diagnostics became worse recently, this is the likely cause. No
   configuration change can correct it.

## Strengths

- **The capability split is correct.** Two servers, each reduced to what it does
  well (`lspconfig.lua:221-252`). The common result is doubled diagnostics and
  two competing completion sources. This setup avoids both.
- **`qml_root` is the strongest part of the config.** Rooting at `shell.qml`
  instead of `.git` (`lspconfig.lua:146-177`) shows a correct understanding of
  how Quickshell configs are laid out. The comment states the reason, which
  makes the code maintainable.
- **Diagnostics are filtered in `handlers`, not in `on_attach`**
  (`lspconfig.lua:188-200`), with a comment that explains why. This is a bug
  that was found and then fixed correctly.
- **Almost every workaround records its reason**: `--no-cmake-calls`, semantic
  tokens off, the Go server's inlay-hint race, `additionalTextEdits` landing at
  the end of the file, and the `isIncomplete` refetch race.
- **Required-property stubs exceed the `ts_ls` baseline.** This feature is better
  than the equivalent in the other servers.

## Improvements

Ranked. Item 1 has the largest effect.

### 1. Move the qmltypes parse off the completion path

`transform_items` calls `props_for_class` for every Class item in the menu
(`configs/qml.lua:869`). On a cache miss that calls
`parse_qmltypes_required`, which reads the whole file with `vim.fn.readfile` and
then walks it line by line in Lua (`configs/qml.lua:200-288`). QtQuick's
`plugins.qmltypes` is approximately one megabyte. The first completion in a QML
body therefore blocks the UI while several of these files are parsed.

The result is cached for each module, so the delay occurs once for each session.
The server may have been blamed for it.

Build the snippet in the accept callback instead, beside
`ensure_import_on_accept`. Only one item is ever accepted, so one module is
parsed instead of all of them.

Measure first:

```sh
wc -l /usr/lib/qt6/qml/QtQuick/plugins.qmltypes
```

### 2. Replace the diagnostic filter with `.qmllint.ini`

`drop_uncreatable` matches on the message text (`lspconfig.lua:182-186`). The
filter stops working if qmlls moves the category into the `code` field.

Put a `.qmllint.ini` with `UncreatableType: disable` at each shell root. This
corrects the behaviour at the server, and also corrects `qmllint` when it is run
from the command line. Then delete the handler block.

### 3. Join the import insert to the previous undo block

`apply_import` runs inside `vim.schedule` (`configs/qml.lua:942`), so the import
is written as its own undo block. After a type is accepted, one `u` removes the
import and leaves the type.

Wrap the `nvim_buf_set_lines` call in `pcall(vim.cmd, "undojoin")`.

### 4. Remove two unused lines

- `on_init = function() end` (`lspconfig.lua:220`) only cancels NvChad's
  semantic-token disable, which `on_attach` then repeats. Delete it.
- `M._pending_import` (`configs/qml.lua:123`) is never read.

## Pitfalls

- **The Go server's diagnostic handlers are still in `on_attach`**
  (`lspconfig.lua:247-248`). The same race applies here as for qmlls, where the
  comment says `on_attach` is too late. The first publish can pass through. Move
  both handlers into a `handlers` table in the config.

- **Arch paths are hardcoded in a config used on more than one machine.**
  `/usr/bin/qmlls6`, `/usr/lib/qt6/bin/qmlformat` and `/usr/lib/qt6/qml` do not
  exist on the macOS machine, which I confirmed. Opening a `.qml` file there
  fails to start two servers. `lua/local.lua` already exists for this purpose.
  Gate the QML servers behind a flag there, or resolve the path with
  `vim.fn.exepath("qmlls6")`.

- **`score_item` is not idempotent.** It reads `item.score_offset` and writes a
  larger value back (`configs/qml.lua:537` and `580`). Scores grow if blink ever
  transforms the same item objects a second time. The snippet is guarded against
  this (`configs/qml.lua:868`); the score is not. Add an `item._qml_scored` flag.

- **`dedupe` keys on `kind .. label`** (`configs/qml.lua:728`). `Button` from
  `QtQuick.Controls` and `Button` from `QtQuick.Controls.Basic` collapse into one
  entry. The surviving entry is chosen by which `detail` string is longer, so the
  module to import cannot be selected.

- **`required_props` reads the file from disk** (`configs/qml.lua:618`). A
  `required property` that was added but not saved is not visible to the
  snippet.

- **One client starts for each shell.** `root_dir` is a function, so editing
  three shells in one session starts three qmlls processes, each with its own
  index. This is the intended trade-off, but it has a memory cost.

  Correction, added 2026-12-11: this design may no longer be necessary. Qt 6.11
  added workspace support to qmlls, so one instance can hold more than one
  project. Before 6.11 this was not supported. The Arch machine runs Qt 6.12.1.
  A single instance with workspace folders could replace the N processes. The
  benefit may be small, because the feature is built around CMake build
  directories and a Quickshell config is not a CMake project. See
  `qml-lsp-research.md`.

## LSP features not in use

- **`documentHighlight`.** Nothing enables it. This is the most valuable missing
  feature for QML: put the cursor on an `id` and see every reference in the file
  highlighted. Both servers support it. It needs about five lines in the
  existing `LspAttach` callback.

- **A committed `.qmlls.ini` for each shell root.** This is Qt's supported
  configuration path and replaces the command-line options. `qmlls6
  --write-defaults` generates one. It also survives a change of editor.

- **`QMLLS_MAX_FILES_TO_SEARCH`.** The default is 20000. If a shell root is near
  a large tree, qmlls walks more files than necessary.

- **Project-wide qmllint.** `vim.diagnostic` shows open buffers only, so a broken
  import in an unopened file is not visible. Trouble is already installed. A
  `qmllint` run across the shell root, into the quickfix list, finds the
  problems of the type described in Quickshell issue #1558.

- **Breadcrumbs from document symbols.** `incline.nvim` is installed and `gO` is
  already mapped to `Snacks.picker.lsp_symbols`. QML object trees nest deeply, so
  a winbar that shows `PanelWindow > ColumnLayout > Repeater` would be useful.

  Correction, added 2026-12-11: this is confirmed, not a guess. Qt 6.9 added an
  outline view to qmlls, which is `textDocument/documentSymbol`. The existing
  `gO` mapping therefore already works in QML buffers.

Not worth the effort: signature help (a shell config holds little JavaScript).

Inlay hints need a re-test, not a decision. qmlls does not advertise them. The
Go server's hints are disabled at `lspconfig.lua:250` because of a map race. The
last commit on that server's `main` branch, `e4d3b59` of 1 May 2026, is "fix:
guard functionSignatures map against concurrent access (#24)". It lands after
the v1.7.0 tag of 17 April 2026, so a binary built from a tag does not hold it.
Build from `main` and test inlay hints again. The link between that commit and
this specific race is plausible but unconfirmed; I read the commit title, not
the diff.

## Sources

- Quickshell issue #1558: <https://github.com/quickshell-mirror/quickshell/issues/1558>
- QTBUG-152042: <https://qt-project.atlassian.net/browse/QTBUG-152042>
- Qt QML Language Server: <https://doc.qt.io/qt-6/qtquick-tool-qmlls.html>
- Arch qt6-doc file list: <https://archlinux.org/packages/extra/any/qt6-doc/files/>
- qmlls for KDE development: <https://nicolasfella.de/posts/qmlls-for-kde-development-2/>

## Limits of this review

I read the configuration only. I did not start Neovim. Every statement about
performance and behaviour comes from reading the code, not from a profile.

I could not check the state of the Arch machine. Three items need commands run
there: whether `qt6-doc` is installed, whether `qmlls6` accepts `--doc-dir`, and
the real size of `plugins.qmltypes`.

I read the hover and stub-detection logic in `lua/qml_docs.lua`. I did not read
the approximately 700 lines that handle rendering and the side drawer.
