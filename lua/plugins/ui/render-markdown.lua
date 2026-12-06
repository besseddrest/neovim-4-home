return {
	"MeanderingProgrammer/render-markdown.nvim",
	dependencies = { "nvim-treesitter/nvim-treesitter", "nvim-tree/nvim-web-devicons" },
	-- Hover floats set filetype=markdown; load on FileType so marks attach.
	ft = { "markdown" },
	cmd = { "RenderMarkdown" },
	opts = {
		enabled = true,
		-- LSP / qml_docs hover buffers are buftype=nofile.
		overrides = {
			buftype = {
				nofile = {
					render_modes = true,
					debounce = 0,
					sign = { enabled = false },
					heading = {
						-- Narrow float: keep headings simple.
						position = "inline",
						width = "block",
						border = false,
						backgrounds = {},
					},
				},
			},
		},
	},
}
