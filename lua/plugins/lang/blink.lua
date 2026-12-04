-- Extends NvChad's blink.cmp setup: QML type expand, singleton import, ranking.
return {
	"saghen/blink.cmp",
	opts = function(_, opts)
		opts = opts or {}

		-- Transform runs for every buffer but configs.qml no-ops unless filetype is qml/qmljs.
		opts.sources = opts.sources or {}
		local prev = opts.sources.transform_items
		opts.sources.transform_items = function(ctx, items)
			if prev then
				items = prev(ctx, items)
			end
			local qml = require("configs.qml")
			if not qml.is_qml_buf(ctx.bufnr) then
				return items
			end
			return qml.transform_items(ctx, items)
		end

		-- QML fuzzy: zero typos + live prefix sort. Do NOT force isIncomplete —
		-- refetch-every-key raced and emptied the menu while the LSP was in flight.
		opts.fuzzy = opts.fuzzy or {}
		local prev_typos = opts.fuzzy.max_typos
		opts.fuzzy.max_typos = function(keyword)
			if vim.bo.filetype == "qml" or vim.bo.filetype == "qmljs" then
				return 0
			end
			if type(prev_typos) == "function" then
				return prev_typos(keyword)
			end
			if type(prev_typos) == "number" then
				return prev_typos
			end
			return math.floor(#keyword / 4)
		end
		opts.fuzzy.sorts = {
			-- Live prefix rank (re-read keyword each sort; transform may be stale).
			function(a, b)
				if vim.bo.filetype ~= "qml" and vim.bo.filetype ~= "qmljs" then
					return
				end
				local line = vim.api.nvim_get_current_line()
				local col = vim.api.nvim_win_get_cursor(0)[2]
				local prefix = line:sub(1, col):match("([%w_]+)$") or ""
				if prefix == "" then
					return
				end
				local function rank(label)
					label = (label or ""):lower()
					local p = prefix:lower()
					if label == p then
						return 4
					end
					if label:sub(1, #p) == p then
						return 3
					end
					return 0
				end
				local ra, rb = rank(a.label), rank(b.label)
				if ra == rb then
					return
				end
				return ra > rb
			end,
			"exact",
			"score",
			"sort_text",
		}

		-- More room after module excludes; default 200 buried Quickshell hits.
		opts.completion = opts.completion or {}
		opts.completion.list = opts.completion.list or {}
		if (opts.completion.list.max_items or 200) < 400 then
			opts.completion.list.max_items = 400
		end

		-- After accepting a QML type (Class or singleton Module), insert a missing import.
		-- Bind every accept key (CR + C-y from the default preset).
		opts.keymap = opts.keymap or {}
		local function qml_accept(cmp)
			local qml = require("configs.qml")
			if not qml.is_qml_buf(0) or not cmp.is_visible() then
				return
			end
			local item = cmp.get_selected_item()
			if not item or not qml.should_import_on_accept(item, vim.api.nvim_get_current_line()) then
				return
			end
			return cmp.accept({
				callback = function()
					qml.ensure_import_on_accept(item)
				end,
			})
		end
		opts.keymap["<CR>"] = { qml_accept, "accept", "fallback" }
		opts.keymap["<C-y>"] = { qml_accept, "select_and_accept", "fallback" }

		-- Menu layout: kind chip | label + module desc | muted kind name.
		opts.completion = opts.completion or {}
		opts.completion.menu = opts.completion.menu or {}
		local menu = opts.completion.menu
		menu.border = "rounded"
		menu.draw = menu.draw or {}
		local draw = menu.draw

		draw.padding = { 0, 1 }
		draw.gap = 1
		draw.columns = {
			{ "kind_icon" },
			{ "label", "label_description", gap = 1 },
			{ "kind" },
		}

		draw.components = draw.components or {}

		-- Padded kind icon so it reads as a chip (NvChad atom-style without atom theme).
		draw.components.kind_icon = {
			ellipsis = false,
			text = function(ctx)
				local icons = require("nvchad.icons.lspkind")
				local icon = icons[ctx.kind] or ctx.kind_icon or "󰈚"
				return " " .. icon .. " "
			end,
			highlight = function(ctx)
				return { { group = ctx.kind_hl, priority = 20000 } }
			end,
		}

		draw.components.kind = {
			ellipsis = false,
			width = { fill = true },
			text = function(ctx)
				return ctx.kind
			end,
			highlight = "Comment",
		}

		draw.components.label_description = {
			-- Quickshell.Services.Pipewire needs more than 30 cols.
			width = { max = 40 },
			text = function(ctx)
				return ctx.label_description
			end,
			highlight = "BlinkCmpLabelDescription",
		}

		-- Match doc float border to the menu.
		opts.completion.documentation = opts.completion.documentation or {}
		opts.completion.documentation.window = opts.completion.documentation.window or {}
		opts.completion.documentation.window.border = "rounded"

		return opts
	end,
}
