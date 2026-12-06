return {
	"mason-org/mason.nvim",
	cmd = { "Mason", "MasonInstall", "MasonUpdate" },
	opts = {
		ui = {
			border = "rounded",
		},
		-- ghostty-ls: not via Mason. Tagged v0.1.0 dies on Ghostty 1.4 CLI.
		-- Binary lives at ~/.local/bin/ghostty-ls (dev build "latest").
		ensure_installed = {
			"lua_ls",
			"html",
			"cssls",
			"markdown_oxide",
			"somesass_ls",
			"eslint",
			"jsonls",
			"sqlls",
			"ts_ls",
			"bashls",
			"dartls",
		},
	},
}


