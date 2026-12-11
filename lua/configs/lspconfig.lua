require("nvchad.configs.lspconfig").defaults()

local servers = {
	"html",
	"cssls",
	"ts_ls",
	"jsonls",
	"markdown_oxide",
	"qml-language-server",
	"qmlls",
	"dartls",
	"astro",
	"eslint",
	"bashls",
	"somesass_ls",
	"sqlls",
	"lua_ls",
	"ghostty",
}

local htmlSettings = {
	cmd = { "vscode-html-language-server", "--stdio" },
	filetypes = { "html", "templ" },
	root_markers = { "package.json", ".git" },
	settings = {},
	init_options = {
		provideFormatter = true,
		embeddedLanguages = { css = true, javascript = true },
		configurationSection = { "html", "css", "javascript" },
	},
}

local cssSettings = {
	cmd = { "vscode-css-language-server", "--stdio" },
	filetypes = { "css", "scss", "less" },
	init_options = { provideFormatter = true },
	root_markers = { "package.json", ".git" },
	settings = {
		css = { validate = true },
		scss = { validate = true },
		less = { validate = true },
	},
}

local tsSettings = {
	init_options = { hostInfo = "neovim" },
	cmd = { "typescript-language-server", "--stdio" },
	filetypes = {
		"javascript",
		"javascriptreact",
		"javascript.jsx",
		"typescript",
		"typescriptreact",
		"typescript.tsx",
	},
	root_markers = { "tsconfig.json", "jsconfig.json", "package.json", ".git", "manifest.json" },
	settings = {
		typescript = {
			format = {
				tabSize = 4,
				indentSize = 4,
			},
		},
		javascript = {
			format = {
				tabSize = 4,
				indentSize = 4,
			},
		},
	},
	handlers = {
		["_typescript.rename"] = function(_, result, ctx)
			local client = assert(vim.lsp.get_client_by_id(ctx.client_id))
			vim.lsp.util.show_document({
				uri = result.textDocument.uri,
				range = {
					start = result.position,
					["end"] = result.position,
				},
			}, client.offset_encoding)
			vim.lsp.buf.rename()
			return vim.NIL
		end,
	},
	commands = {
		["editor.action.showReferences"] = function(command, ctx)
			local client = assert(vim.lsp.get_client_by_id(ctx.client_id))
			local file_uri, position, references = unpack(command.arguments)

			local quickfix_items = vim.lsp.util.locations_to_items(references, client.offset_encoding)
			vim.fn.setqflist({}, " ", {
				title = command.title,
				items = quickfix_items,
				context = {
					command = command,
					bufnr = ctx.bufnr,
				},
			})

			vim.lsp.util.show_document({
				uri = file_uri,
				range = {
					start = position,
					["end"] = position,
				},
			}, client.offset_encoding)

			vim.cmd("botright copen")
		end,
	},
	on_attach = function(client, bufnr)
		vim.api.nvim_buf_create_user_command(bufnr, "LspTypescriptSourceAction", function()
			local source_actions = vim.tbl_filter(function(action)
				return vim.startswith(action, "source.")
			end, client.server_capabilities.codeActionProvider.codeActionKinds)

			vim.lsp.buf.code_action({
				context = {
					only = source_actions,
				},
			})
		end, {})
	end,
}

local jsonSettings = {
	cmd = { "vscode-json-language-server", "--stdio" },
	filetypes = { "json", "jsonc" },
	init_options = {
		provideFormatter = true,
	},
	root_markers = { ".git" },
}

local markdownSettings = {
	cmd = { "markdown-oxide" },
	filetypes = { "markdown" },
	root_markers = { ".git", ".obsidian", ".moxide.toml" },
}

-- A Quickshell config is self contained: the directory that holds shell.qml is
-- the project root and everything under it (components/, utils/, ...) belongs to
-- that config alone. Rooting at the shared git repo instead would index every
-- shell config in one workspace (caelestia Network.qml colliding with Quickshell
-- Network). qmldir/CMakeLists.txt cover real Qt projects.
local function qml_root(bufnr, on_dir)
	local fname = vim.api.nvim_buf_get_name(bufnr)
	local dir = vim.fs.dirname(vim.fs.normalize(fname))

	local shell_root = vim.fs.root(dir, { "shell.qml" })
	if shell_root then
		on_dir(shell_root)
		return
	end

	local qt_root = vim.fs.root(dir, { "qmldir", "CMakeLists.txt" })
	if qt_root then
		on_dir(qt_root)
		return
	end

	-- Multi-shell monorepos (e.g. ~/.config/quickshell with many */shell.qml):
	-- do not use the shared .git root — that floods completion with foreign
	-- workspace components and overwrites system type labels in the Go server.
	local git_root = vim.fs.root(dir, { ".git" })
	if git_root then
		local shells = vim.fn.glob(git_root .. "/*/shell.qml", false, true)
		if type(shells) == "table" and #shells > 1 then
			on_dir(dir)
			return
		end
		on_dir(git_root)
		return
	end

	on_dir(dir)
end

-- Qt's official QML language server. Type aware, so it reports unknown
-- properties, wrong types and unresolved imports. This is the ts_ls of QML.
-- Hover: qmlls 6.12.1 returns empty contents even with --doc-dir pointing at
-- installed qt6-doc .qch files. Local qml_docs fallback covers Qt and Quickshell.
-- UncreatableType noise is off via .qmllint.ini at each shell root (not a handler).
--
-- Semantic tokens are off: after edits qmlls mis-tags comment ranges as
-- type/property (priority 125), which two-tones comments and muddies PathLine.
-- Tree-sitter qmljs highlighting is enough without them.
local qmlls_bin = vim.fn.exepath("qmlls6")
if qmlls_bin == "" then
	qmlls_bin = "/usr/bin/qmlls6"
end
local qmlls_cmd = { qmlls_bin, "--no-cmake-calls" }
if vim.fn.isdirectory("/usr/share/doc/qt6") == 1 then
	qmlls_cmd[#qmlls_cmd + 1] = "--doc-dir"
	qmlls_cmd[#qmlls_cmd + 1] = "/usr/share/doc/qt6"
end
local qmllsSettings = {
	cmd = qmlls_cmd,
	filetypes = { "qml" },
	root_dir = qml_root,
	on_attach = function(client)
		-- Go server owns completion (Class + module detail, property insertText).
		client.server_capabilities.completionProvider = nil
		client.server_capabilities.semanticTokensProvider = nil
	end,
}

-- Third party Go QML server. Knows Quickshell types, imports and snippets and
-- indexes workspace components across files. Hover is usually a one-line stub;
-- qml_docs.hover() prefers qmlls/local prose via is_stub(). Diagnostics are
-- parse errors only, so they are muted to avoid doubling up with qmlls.
-- Definition jumps to the import line for Qt/Quickshell types, so it is
-- disabled — qmlls handles local component and id-ref definitions correctly.
local qmlSettings = {
	cmd = { "qml-language-server" },
	filetypes = { "qml" },
	root_dir = qml_root,
	settings = {
		qml = {
			format = {
				tabSize = vim.o.shiftwidth,
				insertSpaces = vim.o.expandtab,
			},
		},
	},
	-- Config-level handlers so the first publish is muted too (on_attach is too late).
	handlers = {
		["textDocument/publishDiagnostics"] = function() end,
		["textDocument/diagnostic"] = function() end,
	},
	on_attach = function(client, _)
		-- upstream Go race in handler/inlayhints.go: concurrent map read/write
		client.server_capabilities.inlayHintProvider = false
		client.server_capabilities.definitionProvider = false
	end,
}

local dartSettings = {
	cmd = { "dart", "language-server", "--protocol=lsp" },
	filetypes = { "dart" },
	root_markers = { "pubspec.yaml" },
	init_options = {
		onlyAnalyzeProjectsWithOpenFiles = true,
		suggestFromUnimportedLibraries = true,
		closingLabels = true,
		outline = true,
		flutterOutline = true,
	},
	settings = {
		dart = {
			completeFunctionCalls = true,
			showTodos = true,
		},
	},
}

local astroSettings = {
	cmd = { "astro-ls", "--stdio" },
	filetypes = { "astro" },
	root_markers = { "package.json", "tsconfig.json", "jsonconfig.json", ".git" },
}

local eslintSettings = {
	cmd = { "vscode-eslint-language-server", "--stdio" },
	filetypes = {
		"javascript",
		"javascriptreact",
		"javascript.jsx",
		"typescript",
		"typescriptreact",
		"typescript.tsx",
		"vue",
		"svelte",
		"astro",
	},
	root_markers = {
		".eslintrc",
		".eslintrc.json",
		".eslintrc.js",
		".eslintrc.cjs",
		".eslintrc.yaml",
		".eslintrc.yml",
		"eslint.config.js",
		"eslint.config.mjs",
		"eslint.config.cjs",
		"package.json",
	},
	settings = {
		validate = "on",
		packageManager = "npm",
		useESLintClass = true,
		experimental = {
			useFlatConfig = true,
		},
		codeAction = {
			disableRuleComment = {
				enable = true,
				location = "separateLine",
			},
			showDocumentation = {
				enable = true,
			},
		},
		format = false,
	},
	on_attach = function(client, bufnr)
		-- Formatting handled by conform.nvim (prettier)
	end,
}

local luaSettings = {
	cmd = { "lua-language-server" },
	filetypes = { "lua" },
	root_markers = { ".luarc.json", ".luarc.jsonc", ".git", "selene.toml", "stylua.toml" },
	settings = {
		Lua = {
			diagnostics = {
				globals = { "vim", "require" },
			},
			runtime = {
				version = "LuaJIT",
				path = vim.split(package.path, ";"),
			},
			workspace = {
				library = {
					[vim.fn.expand("$VIMRUNTIME/lua")] = true,
					[vim.fn.expand("$VIMRUNTIME/lua/vim/lsp")] = true,
				},
				checkThirdParty = false,
			},
			telemetry = {
				enable = false,
			},
		},
	},
}

local bashSettings = {
	cmd = { "bash-language-server", "start" },
	filetypes = { "sh", "bash", "zsh" },
	root_markers = { ".git", "package.json" },
}

local somesassSettings = {
	cmd = { "somesass-language-server", "--stdio" },
	filetypes = { "scss", "sass" },
	root_markers = { "package.json", ".git" },
}

local sqlSettings = {
	cmd = { "sql-language-server", "up", "--method", "stdio" },
	filetypes = { "sql", "mysql" },
	root_markers = { ".git", "package.json" },
}

-- Ghostty config is key = value with no extension. Path globs set ft=ghostty.
-- Pin dev-build binary: Mason v0.1.0 exits on Ghostty 1.4 (+list-actions --docs).
local ghosttySettings = {
	cmd = { vim.fn.expand("~/.local/bin/ghostty-ls") },
	filetypes = { "ghostty" },
	root_markers = { "config", "config.ghostty" },
}

vim.filetype.add({
	extension = { ghostty = "ghostty" },
	pattern = {
		[".*/ghostty/config.*"] = "ghostty",
		[".*/ghostty/themes/.*"] = "ghostty",
		[".*/com%.mitchellh%.ghostty/config.*"] = "ghostty",
	},
})

vim.lsp.config("html", htmlSettings)
vim.lsp.config("cssls", cssSettings)
vim.lsp.config("ts_ls", tsSettings)
vim.lsp.config("jsonls", jsonSettings)
vim.lsp.config("markdown_oxide", markdownSettings)
if vim.fn.executable("qml-language-server") == 1 then
	vim.lsp.config("qml-language-server", qmlSettings)
else
	servers = vim.tbl_filter(function(s)
		return s ~= "qml-language-server"
	end, servers)
end
if vim.fn.executable(qmlls_bin) == 1 then
	vim.lsp.config("qmlls", qmllsSettings)
else
	servers = vim.tbl_filter(function(s)
		return s ~= "qmlls"
	end, servers)
end
vim.lsp.config("dartls", dartSettings)
vim.lsp.config("astro", astroSettings)
vim.lsp.config("eslint", eslintSettings)
vim.lsp.config("lua_ls", luaSettings)
vim.lsp.config("bashls", bashSettings)
vim.lsp.config("somesass_ls", somesassSettings)
vim.lsp.config("sqlls", sqlSettings)
vim.lsp.config("ghostty", ghosttySettings)
vim.lsp.enable(servers)

-- documentHighlight: Go QML server supports it; qmlls does not advertise it.
local ref_ns = vim.api.nvim_create_namespace("qml_lsp_references")
local function clear_refs(bufnr)
	vim.api.nvim_buf_clear_namespace(bufnr, ref_ns, 0, -1)
end
local function highlight_refs(bufnr)
	if not vim.api.nvim_buf_is_valid(bufnr) then
		return
	end
	clear_refs(bufnr)
	local clients = vim.lsp.get_clients({ bufnr = bufnr, method = "textDocument/documentHighlight" })
	if #clients == 0 then
		return
	end
	local params = vim.lsp.util.make_position_params(0, clients[1].offset_encoding)
	for _, client in ipairs(clients) do
		client:request("textDocument/documentHighlight", params, function(err, result)
			if err or not result or not vim.api.nvim_buf_is_valid(bufnr) then
				return
			end
			for _, ref in ipairs(result) do
				local kind = ref.kind or vim.lsp.protocol.DocumentHighlightKind.Text
				local hl = "LspReferenceText"
				if kind == vim.lsp.protocol.DocumentHighlightKind.Read then
					hl = "LspReferenceRead"
				elseif kind == vim.lsp.protocol.DocumentHighlightKind.Write then
					hl = "LspReferenceWrite"
				end
				local s = ref.range.start
				local e = ref.range["end"]
				vim.api.nvim_buf_set_extmark(bufnr, ref_ns, s.line, s.character, {
					end_row = e.line,
					end_col = e.character,
					hl_group = hl,
				})
			end
		end, bufnr)
	end
end

vim.api.nvim_create_autocmd("LspAttach", {
	callback = function(args)
		local client = vim.lsp.get_client_by_id(args.data.client_id)
		if not client then
			return
		end
		vim.cmd("highlight @comment gui=italic cterm=italic")

		-- Buffer-local so it wins over NvChad's on_attach gd.
		-- Snacks auto-confirms a single hit; opens a picker when there are several.
		vim.keymap.set("n", "gd", function()
			Snacks.picker.lsp_definitions()
		end, { buffer = args.buf, desc = "Go to Definition" })

		if client:supports_method("textDocument/documentHighlight") then
			local bufnr = args.buf
			local group = vim.api.nvim_create_augroup("LspDocumentHighlight_" .. bufnr, { clear = true })
			vim.api.nvim_create_autocmd("CursorHold", {
				group = group,
				buffer = bufnr,
				callback = function()
					highlight_refs(bufnr)
				end,
			})
			vim.api.nvim_create_autocmd({ "CursorMoved", "InsertEnter", "BufLeave" }, {
				group = group,
				buffer = bufnr,
				callback = function()
					clear_refs(bufnr)
				end,
			})
		end
	end,
})

-- diagnostic highlights + virtual_text live in autocmds.lua (theme overrides)

