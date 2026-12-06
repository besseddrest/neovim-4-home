require("nvchad.options")

-- local QML / Quickshell snippets (VSCode format, loaded by NvChad luasnip)
vim.g.vscode_snippets_path = vim.fn.stdpath("config") .. "/snippets"
-- Class completion expands to Type { … } + auto-import (configs/qml.lua). Set false to disable.
vim.g.qml_expand_on_accept = true
-- QML Shift+K card: section order = show order; omit an id to hide it.
-- Ids: header summary example description properties functions signals url
vim.g.qml_docs_sections = { "header", "summary", "example", "properties", "functions", "signals" }
-- vim.g.qml_docs_sections = { "header", "summary", "example", "properties", "functions", "signals", "url" }
-- vim.g.qml_docs_meta = { module = true, inherits = true, cpp = false }
-- vim.g.qml_docs_max_members = 40  -- cap Properties/Functions/Signals lines
-- vim.g.qml_docs_prop_cols = 2  -- Properties: 2 = table, 1 = bullets
-- vim.g.qml_docs_example_teaser = 6  -- example body lines; false = full always
vim.g.qml_docs_view = "side" -- "float" tooltip (default) or "side" right drawer
vim.g.qml_docs_side_width = 80 -- drawer width in columns
-- Gap from editor edges (cells). left = air between code and drawer.
vim.g.qml_docs_side_margin = {
	top = 1,
	right = 1,
	bottom = 2,
	left = 0,
}
-- vim.g.qml_docs_stub_example = false  -- hide Type { /* … */ } when no real example

-- local o = vim.o
local opt = vim.opt

-- terminal general
opt.termguicolors = true
opt.guicursor = "i-ci:ver25-blinkwait500-blinkon500-blinkoff500"
opt.background = "dark"
opt.signcolumn = "yes"
opt.cursorline = true
-- NvChad defaults this to "number" (gutter only). "both" fills the full line.
opt.cursorlineopt = "both"
opt.relativenumber = true
opt.colorcolumn = "80"
opt.previewheight = 30
opt.winborder = "rounded"

-- editing
opt.tabstop = 4
opt.shiftwidth = 4
opt.expandtab = true
opt.softtabstop = 4
opt.wrap = true
opt.linebreak = true
opt.textwidth = 80
opt.number = true
opt.numberwidth = 2
opt.ruler = true
opt.autoindent = true
opt.smartindent = true
opt.cindent = false
opt.clipboard = "unnamedplus"

-- new things
opt.title = true
opt.hlsearch = true
opt.showcmd = true
opt.scrolloff = 10
opt.inccommand = "split"
opt.backspace = { "start", "eol", "indent" }
opt.path:append({ "**" })
opt.wildignore:append({ "*/node_modules/*" })
