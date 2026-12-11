-- Single conform spec (overrides NvChad's minimal default via lazy merge)
return {
	"stevearc/conform.nvim",
	event = "BufWritePre",
	opts = {
		formatters_by_ft = (function()
			local by_ft = {
				css = { "prettier" },
				html = { "prettier" },
				javascript = { "prettier" },
				javascriptreact = { "prettier" },
				json = { "jsonlint" },
				lua = { "stylua" },
				mysql = { "sqlfluff" },
				scss = { "prettier" },
				typescript = { "prettier" },
				typescriptreact = { "prettier" },
			}
			-- PATH's qmlformat is Qt5 (shadowed by qt5-declarative); prefer Qt6.
			local qmlformat = vim.fn.exepath("qmlformat6")
			if qmlformat == "" and vim.fn.executable("/usr/lib/qt6/bin/qmlformat") == 1 then
				qmlformat = "/usr/lib/qt6/bin/qmlformat"
			end
			if qmlformat ~= "" then
				by_ft.qml = { "qmlformat" }
			end
			return by_ft
		end)(),
		format_on_save = function(bufnr)
			if vim.bo[bufnr].filetype == "markdown" then
				return nil
			end
			return { lsp_fallback = true }
		end,
		formatters = {
			-- same prettier args as before (no print-width override)
			prettier = {
				prepend_args = { "--tab-width", "4", "--use-tabs", "false" },
			},
			-- Prefer qmlformat6 on PATH; fall back to the Qt6 absolute path.
			qmlformat = {
				command = (function()
					local bin = vim.fn.exepath("qmlformat6")
					if bin ~= "" then
						return bin
					end
					if vim.fn.executable("/usr/lib/qt6/bin/qmlformat") == 1 then
						return "/usr/lib/qt6/bin/qmlformat"
					end
					return "qmlformat"
				end)(),
			},
		},
	},
}
