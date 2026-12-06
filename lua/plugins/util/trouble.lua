local function claim_trouble()
	local slot = require("side_slot")
	slot.register("trouble", function()
		pcall(function()
			require("trouble").close()
		end)
	end)
	slot.claim("trouble")
end

return {
	"folke/trouble.nvim",
	opts = {
		-- win = { type = "split", position = "right" },
	},
	cmd = "Trouble",
	keys = {
		{
			"<leader>tr",
			function()
				claim_trouble()
				vim.cmd("Trouble diagnostics toggle")
			end,
			desc = "Diagnostics (Trouble)",
		},
		{
			"<leader>tR",
			function()
				claim_trouble()
				vim.cmd("Trouble diagnostics toggle filter.buf=0")
			end,
			desc = "Buffer Diagnostics (Trouble)",
		},
		{
			"<leader>ts",
			function()
				claim_trouble()
				vim.cmd("Trouble symbols toggle focus=false")
			end,
			desc = "Symbols (Trouble)",
		},
		{
			"<leader>td",
			function()
				claim_trouble()
				vim.cmd("Trouble lsp toggle focus=false win.position=right")
			end,
			desc = "LSP Definitions / references / ... (Trouble)",
		},
		{
			"<leader>tl",
			function()
				claim_trouble()
				vim.cmd("Trouble loclist toggle")
			end,
			desc = "Location List (Trouble)",
		},
		{
			"<leader>tq",
			function()
				claim_trouble()
				vim.cmd("Trouble qflist toggle")
			end,
			desc = "Quickfix List (Trouble)",
		},
	},
}
