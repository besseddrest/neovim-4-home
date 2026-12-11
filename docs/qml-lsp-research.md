# qmlls: upstream research

Written 2026-12-11. Records the research behind `qml-lsp-review.md`.

Two questions:

1. Is the common opinion that qmlls is poor in Neovim still accurate?
2. Have there been real improvements?

## 1. The opinion is real, but it is about setup

Most Neovim-specific reports describe setup problems, not a poor server. They
end with "it works now".

Causes seen in those reports:

- The wrong binary name. The executable is `qmlls6` or `qmlls5`, depending on
  the version installed. The default command `qmlls` then fails.
- A Mason-installed binary that cannot start. One report shows an error while
  loading shared libraries: `libodbc.so.2`.
- Root detection. One working config used `.git`-style markers instead of the
  default. The upstream README adds `qmldir`.
- Neovim version. nvim-lspconfig marks its `qmlls.lua` DEPRECATED and directs
  users to the `lsp/` configs, which need Neovim 0.11.

### The substantive complaints come from bug trackers

- A KDE developer's post says qmlls is "still under heavy development" and that
  "there's a number of things missing that you'd expect from a fully featured
  LSP implementation". That post is from 2024.
- JetBrains issue CPP-42186: qmlls resolves types from the same QML module only,
  and marks all other module imports with a warning. The reporter says the same
  server works in Qt Creator and VS Code.
- A second JetBrains issue reports a large memory leak.

### What I could not find

No report from 2026 calls qmlls unusable. Treat this as weak evidence. The
search tool returned no Reddit results across three queries, and most forum
results are from 2024 and 2025. For current community opinion, read
r/QtFramework and similar forums directly.

## 2. Improvements since

All three are navigation features.

### Qt 6.9

- Outline view: "QML Language Server now provides an outline view of the
  document structure." It exposes objects, properties, methods and other
  elements as a hierarchy. This is `textDocument/documentSymbol`.

### Qt 6.11

- "Added go to C++ definition support in QML Language Server." It needs a
  project that targets Qt 6.10 or later, and the C++ file must be listed in the
  module's `qt_add_qml_module SOURCES`. It covers properties and methods of C++
  components.
- "Added workspace support in QML Language Server." One qmlls instance can hold
  more than one project. Before 6.11 this was not supported. Editors declare
  workspace folders and send a `$/addBuildDirs` notification with a build
  directory for each folder.
- Automatic CMake calls. qmlls runs the `all_qmltyperegistration` target at
  startup and when a C++ header changes. It uses one job by default. The feature
  is off by default in Qt Creator.

### Qt 6.12

- A progress indicator for the CMake calls, which the user can cancel. Stated as
  planned in the 6.11 blog post.

### Still absent

No release note from 6.9 to 6.12 mentions documentation hints or hover
documentation, semantic tokens, qmllint quick fixes or code actions, rename,
find usages, inlay hints, or `docDir` auto-detection. The gaps this config works
around are still gaps.

## 3. State of the Go server

The second server in this config is `cushycush/qml-language-server`.

- Go, no CGO. It uses `gotreesitter` with an embedded `tree-sitter-qmljs`
  grammar.
- 116 stars, 6 forks, 3 open issues.
- Last tag v1.7.0, 17 April 2026. Last commit on `main` 1 May 2026, about seven
  months before this note. Most commits came in a burst from 14 April to 1 May
  2026.
- The README makes no claim about being production-ready or experimental, and
  has no known-limitations section.
- It names Quickshell directly: "types, imports, singletons, and boilerplate
  snippets". It discovers Qt types at startup by parsing `.qmltypes` and `qmldir`
  from the Qt installation.
- It reads `.qmlls.ini` for Quickshell and custom import paths. Both servers in
  this config therefore read that file, which supports improvement 2 in the
  review.

### Action: re-test inlay hints

The last commit on `main`, `e4d3b59` of 1 May 2026, is "fix: guard
functionSignatures map against concurrent access (#24)". It lands after the
v1.7.0 tag, so a binary built from a tag does not hold it.

`lspconfig.lua:250` disables `inlayHintProvider` because of a map race. Build
from `main` and test again.

The link between that commit and this specific race is plausible but
unconfirmed. I read the commit title, not the diff.

## Open issues on the Go server

None concern inlay-hint races or hover quality.

- #29 "Context-specific suggestions", opened 4 August 2026
- #28 "Pop-up windows inside braces", opened 20 May 2026
- #27 "Cannot find vscode extension", opened 15 May 2026

## Sources

- Qt 6.11 qmlls blog: <https://www.qt.io/blog/whats-new-in-qml-language-server-in-6.11>
- What's New in Qt 6.11: <https://doc.qt.io/qt-6/whatsnew611.html>
- What's New in Qt 6.10: <https://doc.qt.io/qt-6/whatsnew610.html>
- What's New in Qt 6.9: <https://doc.qt.io/qt-6/whatsnew69.html>
- qmlls for KDE development: <https://nicolasfella.de/posts/qmlls-for-kde-development/>
- JetBrains CPP-42186: <https://youtrack.jetbrains.com/projects/CPP/issues/CPP-42186/Build-path-does-not-seem-to-be-passed-to-QML-language-server>
- nvim-lspconfig qmlls.lua: <https://github.com/neovim/nvim-lspconfig/blob/master/lua/lspconfig/configs/qmlls.lua>
- Setting up qmlls with neovim: <https://forum.qt.io/topic/157313/setting-up-qmlls-with-neovim>
- cushycush/qml-language-server: <https://github.com/cushycush/qml-language-server>

## Limits of this research

I read web pages only. I ran nothing on the Arch machine and read no source code
of either server.

For the Go server I read the README, the issue list, commit titles and the tag
list. I did not read any diff.

I did not read the "What's New in Qt 6.12" page.

The absence of 2026 complaints is weak evidence, for the reason given in
section 1.
