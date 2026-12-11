-- Local QML type docs fallback when LSP hover is empty/stub.
-- Qt: scripts/qch2md.py from installed qt6-doc .qch. qmlls 6.12.1 returns empty
-- hover even with a valid --doc-dir, so this fallback is required.
-- Quickshell: scripts/qs2md.py mirror.
-- On miss, auto-extracts a PascalCase type from .qch once, then shows it.
-- Display style: "card" (LSP-like layout) or "raw" (full markdown). Toggle with
--   :lua require("qml_docs").toggle_style()  or  vim.g.qml_docs_style
-- Card sections (order = show order; omit to hide):
--   vim.g.qml_docs_sections = { "header", "summary", "example", "properties", … }
-- Meta line bits: vim.g.qml_docs_meta = { module = true, inherits = true, cpp = false }
-- Cap list length: vim.g.qml_docs_max_members = 40  (nil = no cap)
-- Property columns: vim.g.qml_docs_prop_cols = 2  (1 = bullets, 2 = table)
-- Example teaser lines (body only); false/0 = full. In float/side: e toggles, E collapses.
--   vim.g.qml_docs_example_teaser = 6
-- View: "float" (tooltip) or "side" (right drawer). Toggle: require("qml_docs").toggle_view()
--   vim.g.qml_docs_view = "side"
--   vim.g.qml_docs_side_width = 56
-- Edge gap (columns/rows) for the side drawer:
--   vim.g.qml_docs_side_margin = { top = 1, right = 1, bottom = 2, left = 0 }
-- Data: stdpath("data")/qml-docs/{index.json,Type.md}.

local M = {}

local root = vim.fn.stdpath("data") .. "/qml-docs"
local script = vim.fn.stdpath("config") .. "/scripts/qch2md.py"
local index ---@type table<string, { body_file: string, summary: string, url: string }>|nil

--- Names we already tried and failed (no qch page). Avoid repeat work.
local miss_cache = {} ---@type table<string, true>
--- In-flight extracts so double-K does not spawn two processes.
local inflight = {} ---@type table<string, true>
--- Right-side drawer win/buf (view = "side").
local side_win ---@type integer|nil
local side_buf ---@type integer|nil
--- Last hover float win (view = "float").
local float_win ---@type integer|nil
--- Next open_md should focus the docs window (K toggle).
local focus_next = false

local function close_hover_float()
	if float_win and vim.api.nvim_win_is_valid(float_win) then
		pcall(vim.api.nvim_win_close, float_win, true)
	end
	float_win = nil
	-- Any leftover focus_id = qml_docs float.
	for _, win in ipairs(vim.api.nvim_list_wins()) do
		local ok = pcall(vim.api.nvim_win_get_var, win, "qml_docs")
		if ok then
			pcall(vim.api.nvim_win_close, win, true)
		end
	end
end

--- Valid card section ids (order in DEFAULT_SECTIONS is the default layout).
local SECTION_IDS = {
	header = true,
	summary = true,
	example = true,
	description = true,
	properties = true,
	functions = true,
	signals = true,
	url = true,
}

local DEFAULT_SECTIONS = {
	"header",
	"summary",
	"example",
	"description",
	"properties",
	"functions",
	"signals",
	"url",
}

local DEFAULT_META = {
	module = true,
	inherits = true,
	cpp = true,
}

---@return "card"|"raw"
local function style()
	local s = vim.g.qml_docs_style
	if s == "raw" or s == "card" then
		return s
	end
	return "card"
end

--- Ordered section list. Invalid ids are dropped. Empty/invalid g → default.
---@return string[]
local function sections()
	local g = vim.g.qml_docs_sections
	if type(g) ~= "table" or #g == 0 then
		return vim.deepcopy(DEFAULT_SECTIONS)
	end
	local out, seen = {}, {}
	for _, id in ipairs(g) do
		if type(id) == "string" and SECTION_IDS[id] and not seen[id] then
			out[#out + 1] = id
			seen[id] = true
		end
	end
	if #out == 0 then
		return vim.deepcopy(DEFAULT_SECTIONS)
	end
	return out
end

--- Which header meta chips to show.
---@return { module: boolean, inherits: boolean, cpp: boolean }
local function meta_opts()
	local g = vim.g.qml_docs_meta
	local out = vim.deepcopy(DEFAULT_META)
	if type(g) ~= "table" then
		return out
	end
	for _, key in ipairs({ "module", "inherits", "cpp" }) do
		if g[key] ~= nil then
			out[key] = not not g[key]
		end
	end
	return out
end

---@return integer|nil
local function max_members()
	local n = vim.g.qml_docs_max_members
	if type(n) == "number" and n > 0 then
		return math.floor(n)
	end
	return nil
end

--- Property layout columns (1 = bullet list, 2 = markdown table). Default 2.
---@return integer
local function prop_cols()
	local n = vim.g.qml_docs_prop_cols
	if n == 1 or n == 2 then
		return n
	end
	return 2
end

local function load_index()
	if index then
		return index
	end
	local path = root .. "/index.json"
	local fh = io.open(path, "r")
	if not fh then
		index = {}
		return index
	end
	local ok, data = pcall(vim.json.decode, fh:read("*a"))
	fh:close()
	index = {}
	if ok and type(data) == "table" then
		for _, row in ipairs(data) do
			if row.type_name then
				index[row.type_name] = row
			end
		end
	end
	return index
end

---@return string|nil
local function word_under_cursor()
	local word = vim.fn.expand("<cword>")
	if word == "" then
		return nil
	end
	return word
end

--- Only auto-extract things that look like QML type names (PascalCase).
---@param name string
---@return boolean
local function looks_like_type(name)
	return name:match("^[A-Z][A-Za-z0-9]+$") ~= nil
end

---@param name string
---@return string|nil markdown, table|nil entry
local function body_for(name)
	local entry = load_index()[name]
	if not entry or not entry.body_file then
		return nil, nil
	end
	local path = root .. "/" .. entry.body_file
	local fh = io.open(path, "r")
	if not fh then
		return nil, nil
	end
	local text = fh:read("*a")
	fh:close()
	return text, entry
end

--- UTF-8 non-breaking space → normal space (Quickshell docs).
---@param s string
---@return string
local function clean_spaces(s)
	return (s:gsub("\194\160", " "):gsub("%s+", " "))
end

--- Apply header metadata from a single line. Returns true when the line is consumed.
--- Does not overwrite fields already set (example `import QtQuick 2.0` must not win).
---@param info table
---@param trimmed string
---@return boolean
local function take_meta(info, trimmed)
	trimmed = clean_spaces(trimmed)
	trimmed = trimmed:gsub("^%- %s*", "")

	if trimmed:match("^[Ii]mport [Ss]tatement:") then
		if not info.module then
			info.module = trimmed:match("[Ii]mport [Ss]tatement:%s*import%s+(.+)")
				or trimmed:match("[Ii]mport [Ss]tatement:%s*(.+)")
		end
		return true
	end
	-- Standalone import line (Quickshell / card header), not a mid-doc example.
	if trimmed:match("^`import ") or (trimmed:match("^import [%w%.]+") and not trimmed:match("%{")) then
		if not info.module then
			info.module = trimmed:gsub("^`", ""):gsub("`$", ""):gsub("^import%s+", "")
		end
		return true
	end
	if trimmed:match("^[Ee]xtends:") or trimmed:match("^[Ii]nherits:") then
		if not info.inherits then
			local v = trimmed:match(":%s*`?([^`]+)`?")
			if v then
				info.inherits = vim.trim(v:gsub("^Inherits:%s*", ""))
			end
		end
		return true
	end
	if trimmed:match("^[Ii]n C%+%+:") then
		if not info.cpp then
			info.cpp = trimmed:match(":%s*`?([^`]+)`?") or trimmed
		end
		return true
	end
	-- Noise for a hover card (often 100+ names).
	if trimmed:match("^[Ii]nherited [Bb]y:") or trimmed:match("^[Dd]eprecated") then
		return true
	end
	return false
end

--- Drop or clean description lines that only introduce a moved example block.
---@param line string
---@return string|nil cleaned line, or nil to drop
local function scrub_desc_line(line)
	-- Keep fences and indented code untouched (second examples live in description).
	if line:match("^```") or line:match("^%s+") then
		return line
	end
	local t = vim.trim(line)
	if t == "" then
		return ""
	end
	local lower = t:lower()
	-- Filler that only introduces the example already shown above.
	if lower:find("the following example", 1, true) == 1 or lower:find("the following snippet", 1, true) == 1 then
		return nil
	end
	if lower == "for example:" or lower == "for example" or lower == "example usage:" or lower == "example usage" then
		return nil
	end
	if lower:find("use html-style markup", 1, true) == 1 or lower:find("use markdown to define", 1, true) == 1 then
		return nil
	end
	-- Cut trailing example cues left after the code block moved to the top.
	local cleaned = t
		:gsub("[%.,;:%s]+[Ff]or example,?.-$", "")
		:gsub("[%.,;:%s]*[Ff]or example:?%s*$", "")
		:gsub("[%.,;:%s]*[Ll]ike this:?%s*$", "")
	cleaned = vim.trim(cleaned)
	if cleaned == "" then
		return nil
	end
	return cleaned
end

--- Pull (since x.y) into tags; return cleaned rest.
---@param more string
---@param tags string[]
---@return string
local function take_since(more, tags)
	local since = more:match("%(since%s+([^%)]+)%)")
	if since then
		tags[#tags + 1] = "since " .. since
		more = vim.trim(more:gsub("%s*%(since%s+[^%)]+%)%s*", " "))
	end
	return more
end

--- Format a property/function/signal bullet for the card.
---@param raw string
---@return string
local function format_member(raw)
	raw = vim.trim(clean_spaces(raw))
	if raw == "" then
		return raw
	end

	local tags = {}

	-- Function / signal: "Type name(args)" or "name(args)" / "void name(args) (since x)"
	local ret, fname, args, trail =
		raw:match("^([%w_%.<>*%[%]]+)%s+([%w_]+)%s*%((.-)%)%s*(.*)$")
	if not ret then
		fname, args, trail = raw:match("^([%w_]+)%s*%((.-)%)%s*(.*)$")
	end
	if fname then
		trail = take_since(vim.trim(trail or ""), tags)
		local line = string.format("**%s**(%s)", fname, args or "")
		if ret then
			line = line .. " : `" .. ret .. "`"
		end
		if #tags > 0 then
			line = line .. " · *" .. table.concat(tags, " · ") .. "*"
		end
		if trail ~= "" then
			if #trail > 140 then
				trail = trail:sub(1, 137) .. "…"
			end
			line = line .. " — " .. trail
		end
		return line
	end

	-- Qt grouped form: "border border.color : color" / "anchors anchors.left : AnchorLine"
	local group, dotted, rest = raw:match("^([%w_]+)%s+([%w_%.]+)%s*:%s*(.+)$")
	local name, body
	if group and dotted and dotted:find(group, 1, true) == 1 then
		name, body = dotted, rest
	else
		name, body = raw:match("^([%w_%.]+)%s*:%s*(.+)$")
	end
	if not name then
		return raw
	end
	body = vim.trim(body)

	local ty, more

	if body:sub(1, 1) == "[" then
		local close = body:find("]", 1, true)
		if close then
			ty = body:sub(1, close)
			more = vim.trim(body:sub(close + 1))
			-- Drop "field:type field:type" noise after group types.
			while true do
				local stripped = more:gsub("^[%w_]+:[%w_%.<>]+%s*", "", 1)
				if stripped == more then
					break
				end
				more = stripped
			end
			more = vim.trim(more)
		end
	else
		ty, more = body:match("^([%w_%.<>*%[%]]+)%s*(.*)$")
		more = more or ""
	end
	ty = ty and vim.trim(ty) or nil
	more = vim.trim(more or "")

	if more:match("^readonly%s+") then
		tags[#tags + 1] = "readonly"
		more = vim.trim(more:gsub("^readonly%s+", ""))
	end
	more = take_since(more, tags)
	-- "No details provided" is dead weight.
	if more:lower() == "no details provided" then
		more = ""
	end
	if #more > 140 then
		more = more:sub(1, 137) .. "…"
	end

	local line = string.format("**%s** : `%s`", name, ty or "?")
	if #tags > 0 then
		line = line .. " · *" .. table.concat(tags, " · ") .. "*"
	end
	if more ~= "" then
		line = line .. " — " .. more
	end
	return line
end

--- Compact cell for 2-col tables: name + type + tags, no long blurb. Pipe-safe.
---@param raw string
---@return string
local function format_member_cell(raw)
	local line = format_member(raw)
	-- Drop " — description" so two columns stay narrow.
	line = line:gsub("%s*—%s*.*$", "")
	line = line:gsub("|", "\\|")
	return line
end

--- Parse extracted markdown into structured fields (qch + qs shapes).
---@param md string
---@param name string
---@param entry table|nil
---@return table
local function parse_doc(md, name, entry)
	local lines = vim.split(md, "\n", { plain = true })
	local info = {
		name = name,
		module = nil,
		inherits = nil,
		cpp = nil,
		summary = entry and entry.summary or nil,
		url = entry and entry.url or nil,
		description = {},
		example = nil,
		properties = {},
		functions = {},
		signals = {},
		other = {},
	}

	-- Strip trailing url block we sometimes append
	local body_lines = {}
	for i, line in ipairs(lines) do
		if line == "---" and i > 1 and lines[i + 1] and lines[i + 1]:match("^https?://") then
			info.url = info.url or lines[i + 1]
			break
		end
		body_lines[#body_lines + 1] = line
	end

	local section = "header" -- header | description | properties | functions | signals | other
	local i = 1
	local n = #body_lines

	local function heading_kind(line)
		local h = line:match("^#+%s+(.+)")
		if not h then
			return nil
		end
		local hl = h:lower()
		if hl:find("propert") then
			return "properties"
		end
		if hl:find("function") or hl:find("method") then
			return "functions"
		end
		if hl:find("signal") then
			return "signals"
		end
		if hl:find("detailed description") or hl:find("^description") or hl:find("example") then
			return "description"
		end
		if hl:find("see also") or hl:find("member") or hl:find("performance") or hl:find("appearance") then
			return "other"
		end
		return "other"
	end

	local function take_code()
		local code = { body_lines[i] }
		i = i + 1
		while i <= n and not body_lines[i]:match("^```") do
			code[#code + 1] = body_lines[i]
			i = i + 1
		end
		if i <= n then
			code[#code + 1] = body_lines[i]
			i = i + 1
		end
		return table.concat(code, "\n")
	end

	-- Title line
	if body_lines[1] and body_lines[1]:match("^#%s+") then
		local title = body_lines[1]:gsub("^#%s+", ""):gsub("%s+QML Type%s*$", "")
		info.name = title ~= "" and title or name
		i = 2
	end

	while i <= n do
		local line = body_lines[i]
		local kind = heading_kind(line)
		if kind then
			section = kind
			i = i + 1
		elseif section == "header" then
			local trimmed = vim.trim(line)
			if trimmed == "" then
				i = i + 1
			elseif take_meta(info, trimmed) then
				i = i + 1
			elseif trimmed:match("^```") then
				if not info.example then
					info.example = take_code()
				else
					i = i + 1
				end
			elseif not info.summary or info.summary == "" then
				info.summary = trimmed
				i = i + 1
				-- Stay in header so Import/Inherits bullets after the blurb still land.
			else
				-- Second prose line in header → start of description.
				section = "description"
			end
		elseif section == "description" then
			local trimmed = vim.trim(line)
			if take_meta(info, trimmed) then
				i = i + 1
			elseif line:match("^```") then
				local block = take_code()
				if not info.example then
					info.example = block
				else
					vim.list_extend(info.description, vim.split(block, "\n", { plain = true }))
					info.description[#info.description + 1] = ""
				end
			else
				info.description[#info.description + 1] = line
				i = i + 1
			end
		elseif section == "properties" or section == "functions" or section == "signals" then
			local t = vim.trim(line)
			if t:match("^%-") then
				info[section][#info[section] + 1] = t:gsub("^%- %s*", "")
			elseif t ~= "" and not t:match("^#") then
				local list = info[section]
				if #list > 0 then
					list[#list] = list[#list] .. " " .. t
				end
			end
			i = i + 1
		else
			-- Still pull meta if a stray line shows up late.
			if take_meta(info, vim.trim(line)) then
				i = i + 1
			else
				info.other[#info.other + 1] = line
				i = i + 1
			end
		end
	end

	-- Drop summary duplicates, meta leftovers, and example filler from description.
	local desc = {}
	for _, line in ipairs(info.description) do
		local trimmed = vim.trim(line)
		if trimmed == "" then
			if #desc > 0 and desc[#desc] ~= "" then
				desc[#desc + 1] = ""
			end
		elseif info.summary and trimmed == info.summary then
			-- skip
		elseif take_meta(info, trimmed) then
			-- consumed into fields
		else
			-- Do not use `and/or` here: scrub may return nil to drop a line.
			local cleaned = line
			if info.example then
				cleaned = scrub_desc_line(line)
			end
			if cleaned == nil then
				-- drop filler
			elseif cleaned == "" then
				if #desc > 0 and desc[#desc] ~= "" then
					desc[#desc + 1] = ""
				end
			else
				desc[#desc + 1] = cleaned
			end
		end
	end
	while desc[1] == "" do
		table.remove(desc, 1)
	end
	while #desc > 0 and desc[#desc] == "" do
		table.remove(desc)
	end
	info.description = desc

	if (not info.summary or info.summary == "") and #info.description > 0 then
		info.summary = vim.trim(info.description[1])
		table.remove(info.description, 1)
		while info.description[1] == "" do
			table.remove(info.description, 1)
		end
	end

	return info
end

--- LSP-like card layout. Section order/visibility from vim.g.qml_docs_sections.
---@param info table
---@return string
local function format_card(info)
	local out = {}
	local function add(s)
		out[#out + 1] = s
	end

	--- @param title string
	--- @param items string[]
	--- @param cols integer|nil  1 = bullets, 2 = table (compact cells)
	local function emit_list(title, items, cols)
		if #items == 0 then
			return
		end
		local cap = max_members()
		local n = #items
		local limit = cap and math.min(cap, n) or n
		cols = cols or 1
		add("## " .. title)
		add("")
		if cols >= 2 then
			add("| | |")
			add("| :--- | :--- |")
			local i = 1
			while i <= limit do
				local left = format_member_cell(items[i])
				local right = ""
				if i + 1 <= limit then
					right = format_member_cell(items[i + 1])
				end
				add("| " .. left .. " | " .. right .. " |")
				i = i + 2
			end
			if limit < n then
				add(string.format("| *… %d more* | |", n - limit))
			end
		else
			for i = 1, limit do
				add("- " .. format_member(items[i]))
			end
			if limit < n then
				add(string.format("- *… %d more*", n - limit))
			end
		end
		add("")
	end

	local emitters = {
		header = function()
			add("**" .. info.name .. "** — type")
			local mopts = meta_opts()
			local meta = {}
			if mopts.module and info.module then
				meta[#meta + 1] = "*" .. info.module:gsub("^import%s+", "") .. "*"
			end
			if mopts.inherits and info.inherits then
				meta[#meta + 1] = "inherits `" .. info.inherits:gsub("^Inherits:%s*", "") .. "`"
			end
			if mopts.cpp and info.cpp then
				meta[#meta + 1] = "C++ `" .. vim.trim(info.cpp) .. "`"
			end
			if #meta > 0 then
				add(table.concat(meta, " · "))
			end
			add("")
		end,
		summary = function()
			if info.summary and info.summary ~= "" then
				add(info.summary)
				add("")
			end
		end,
		example = function()
			if info.example then
				add(info.example)
				add("")
			elseif vim.g.qml_docs_stub_example ~= false then
				add("```qml")
				add(info.name .. " { /* … */ }")
				add("```")
				add("")
			end
		end,
		description = function()
			if #info.description > 0 then
				add("## Description")
				add("")
				for _, line in ipairs(info.description) do
					add(line)
				end
				add("")
			end
		end,
		properties = function()
			emit_list("Properties", info.properties, prop_cols())
		end,
		functions = function()
			emit_list("Functions", info.functions, 1)
		end,
		signals = function()
			emit_list("Signals", info.signals, 1)
		end,
		url = function()
			if info.url and info.url ~= "" then
				add("---")
				add(info.url)
			end
		end,
	}

	for _, id in ipairs(sections()) do
		local emit = emitters[id]
		if emit then
			emit()
		end
	end

	local text = table.concat(out, "\n")
	text = text:gsub("\n\n\n+", "\n\n")
	return vim.trim(text) .. "\n"
end

---@param md string
---@param name string
---@param entry table|nil
---@return string
local function present(md, name, entry)
	if style() == "raw" then
		if entry and entry.url and entry.url ~= "" and not md:find(entry.url, 1, true) then
			return md .. "\n\n---\n" .. entry.url .. "\n"
		end
		return md
	end
	return format_card(parse_doc(md, name, entry))
end

--- Body lines shown before "… [e] expand". false/0 disables. Default 6.
---@return integer|nil
local function example_teaser()
	local n = vim.g.qml_docs_example_teaser
	if n == false or n == 0 then
		return nil
	end
	if type(n) == "number" and n > 0 then
		return math.floor(n)
	end
	return 6
end

--- First fenced code block range (1-based inclusive), or nil.
---@param lines string[]
---@return integer|nil start, integer|nil stop
local function first_fence_range(lines)
	local start_i
	for i, line in ipairs(lines) do
		if line:match("^```") then
			if not start_i then
				start_i = i
			else
				return start_i, i
			end
		end
	end
	return nil, nil
end

---@param lines string[]
---@param teaser integer
---@return string[]|nil collapsed, or nil if already short / no fence
local function collapse_first_example(lines, teaser)
	local s, e = first_fence_range(lines)
	if not s or not e then
		return nil
	end
	local body = e - s - 1
	if body <= teaser then
		return nil
	end
	local lang = lines[s]:match("^```(%w*)") or ""
	local hint = (lang == "py" or lang == "python" or lang == "sh") and "# … [e] expand" or "// … [e] expand"

	local out = {}
	for i = 1, s + teaser do
		out[#out + 1] = lines[i]
	end
	out[#out + 1] = hint
	out[#out + 1] = lines[e]
	for i = e + 1, #lines do
		out[#out + 1] = lines[i]
	end
	return out
end

---@return "float"|"side"
local function view_mode()
	local v = vim.g.qml_docs_view
	if v == "side" or v == "drawer" then
		return "side"
	end
	return "float"
end

---@param win integer
---@param max_height integer
local function fit_float_height(win, max_height)
	if not win or not vim.api.nvim_win_is_valid(win) then
		return
	end
	-- Side drawer keeps full editor height.
	local cfg = vim.api.nvim_win_get_config(win)
	if cfg.relative == "editor" and type(cfg.height) == "number" and cfg.height >= math.floor(vim.o.lines * 0.8) then
		return
	end
	local buf = vim.api.nvim_win_get_buf(win)
	local ok, text_h = pcall(vim.api.nvim_win_text_height, win, { max_height = max_height })
	local h
	if ok and text_h and text_h.all then
		h = text_h.all
	else
		h = vim.api.nvim_buf_line_count(buf)
	end
	h = math.max(1, math.min(h, max_height))
	pcall(vim.api.nvim_win_set_height, win, h)
end

local function close_side()
	if side_win and vim.api.nvim_win_is_valid(side_win) then
		pcall(vim.api.nvim_win_close, side_win, true)
	end
	side_win = nil
	-- bufhidden=wipe clears side_buf when the win closes
	if side_buf and not vim.api.nvim_buf_is_valid(side_buf) then
		side_buf = nil
	end
	pcall(function()
		require("side_slot").clear("qml_docs")
	end)
end

local function bind_dismiss_keys(bufnr)
	if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
		return
	end
	local opts = { buffer = bufnr, silent = true, nowait = true }
	vim.keymap.set("n", "q", function()
		M.dismiss()
	end, vim.tbl_extend("force", opts, { desc = "Dismiss QML docs" }))
	vim.keymap.set("n", "<Esc>", function()
		M.dismiss()
	end, vim.tbl_extend("force", opts, { desc = "Dismiss QML docs" }))
end

--- Screen-edge gaps for the side drawer. Values are cells (rows/cols).
---@return { top: integer, right: integer, bottom: integer, left: integer }
local function side_margin()
	local d = { top = 1, right = 1, bottom = 2, left = 0 }
	local g = vim.g.qml_docs_side_margin
	if type(g) ~= "table" then
		return d
	end
	for _, key in ipairs({ "top", "right", "bottom", "left" }) do
		local v = g[key]
		if type(v) == "number" and v >= 0 then
			d[key] = math.floor(v)
		end
	end
	return d
end

--- Right-edge drawer (editor-relative float). Reuses one win/buf.
---@param show_lines string[]
---@param title string|nil
---@param focus boolean|nil
---@return integer bufnr, integer winnr
local function open_side(show_lines, title, focus)
	local slot = require("side_slot")
	slot.claim("qml_docs")

	local m = side_margin()
	local cols = vim.o.columns
	local lines = vim.o.lines

	local width = vim.g.qml_docs_side_width
	if type(width) ~= "number" or width < 20 then
		width = math.min(72, math.max(42, math.floor(cols * 0.38)))
	else
		width = math.floor(width)
	end
	-- Fit inside editor after edge margins (left gap shrinks max width from the code side).
	local max_w = math.max(20, cols - m.right - m.left)
	width = math.min(width, max_w)
	local height = math.max(5, lines - m.top - m.bottom - 1) -- -1 cmdline row
	-- Anchor NE: top-right corner sits at (row, col).
	local row = m.top
	local col = cols - m.right

	if not side_buf or not vim.api.nvim_buf_is_valid(side_buf) then
		side_buf = vim.api.nvim_create_buf(false, true)
		vim.bo[side_buf].buftype = "nofile"
		vim.bo[side_buf].bufhidden = "wipe"
		vim.bo[side_buf].swapfile = false
		vim.bo[side_buf].filetype = "markdown"
		vim.b[side_buf].snacks_scroll = false
	end

	vim.bo[side_buf].modifiable = true
	vim.api.nvim_buf_set_lines(side_buf, 0, -1, false, show_lines)
	vim.bo[side_buf].modifiable = false

	local win_opts = {
		relative = "editor",
		anchor = "NE",
		row = row,
		col = col,
		width = width,
		height = height,
		border = "rounded",
		title = title and (" " .. title .. " ") or " QML ",
		title_pos = "center",
		style = "minimal",
		zindex = 45,
	}

	local enter = focus == true
	if side_win and vim.api.nvim_win_is_valid(side_win) then
		pcall(vim.api.nvim_win_set_config, side_win, win_opts)
		pcall(vim.api.nvim_win_set_buf, side_win, side_buf)
		if enter then
			pcall(vim.api.nvim_set_current_win, side_win)
		end
	else
		side_win = vim.api.nvim_open_win(side_buf, enter, win_opts)
	end

	-- Drop other right-edge floats that never registered with side_slot.
	slot.close_right_floats(side_win)

	vim.wo[side_win].wrap = true
	vim.wo[side_win].linebreak = true
	vim.wo[side_win].conceallevel = 2
	vim.wo[side_win].concealcursor = "n"
	vim.wo[side_win].scrolloff = 0
	vim.wo[side_win].sidescrolloff = 0
	vim.wo[side_win].number = false
	vim.wo[side_win].relativenumber = false
	vim.wo[side_win].signcolumn = "no"
	vim.wo[side_win].cursorline = true
	vim.wo[side_win].foldenable = false
	pcall(function()
		vim.api.nvim_set_option_value("winblend", 5, { win = side_win })
	end)

	pcall(vim.treesitter.start, side_buf, "markdown")
	local ok_ui, ui = pcall(require, "render-markdown.core.ui")
	if ok_ui then
		pcall(ui.update, side_buf, side_win, "QmlDocs", true)
	end

	bind_dismiss_keys(side_buf)
	-- Wipe tracking when the window goes away.
	vim.api.nvim_create_autocmd("WinClosed", {
		pattern = tostring(side_win),
		once = true,
		callback = function()
			side_win = nil
			if side_buf and not vim.api.nvim_buf_is_valid(side_buf) then
				side_buf = nil
			end
		end,
	})

	return side_buf, side_win
end

--- Re-parse markdown fences + refresh render-markdown after buffer rewrite.
---@param bufnr integer
---@param winnr integer
local function rehighlight_float(bufnr, winnr)
	if not vim.api.nvim_buf_is_valid(bufnr) then
		return
	end
	-- open_floating_preview already set filetype=markdown + treesitter; restart so
	-- fenced ```qml injections reattach after our teaser rewrite.
	pcall(vim.treesitter.stop, bufnr)
	pcall(vim.treesitter.start, bufnr, "markdown")
	local ok_ui, ui = pcall(require, "render-markdown.core.ui")
	if ok_ui and winnr and vim.api.nvim_win_is_valid(winnr) then
		pcall(ui.update, bufnr, winnr, "QmlDocs", true)
	end
end

--- Buffer-local e / E for example teaser. full_lines is the uncollapsed card.
---@param bufnr integer
---@param winnr integer
---@param max_height integer
---@param full_lines string[]
---@param teaser integer
local function setup_example_teaser_keys(bufnr, winnr, max_height, full_lines, teaser)
	vim.b[bufnr].qml_docs_full_lines = full_lines
	vim.b[bufnr].qml_docs_teaser = teaser
	vim.b[bufnr].qml_docs_collapsed = true

	local function write(lines, collapsed_flag)
		vim.bo[bufnr].modifiable = true
		vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
		vim.bo[bufnr].modifiable = false
		vim.b[bufnr].qml_docs_collapsed = collapsed_flag
		rehighlight_float(bufnr, winnr)
		fit_float_height(winnr, max_height)
	end

	local map_opts = { buffer = bufnr, silent = true, nowait = true }

	vim.keymap.set("n", "e", function()
		if not vim.api.nvim_buf_is_valid(bufnr) then
			return
		end
		local full = vim.b[bufnr].qml_docs_full_lines
		if not full then
			return
		end
		if vim.b[bufnr].qml_docs_collapsed then
			write(full, false)
		else
			local again = collapse_first_example(full, vim.b[bufnr].qml_docs_teaser or teaser)
			if again then
				write(again, true)
			end
		end
	end, vim.tbl_extend("force", map_opts, { desc = "QML docs: toggle example" }))

	vim.keymap.set("n", "E", function()
		if not vim.api.nvim_buf_is_valid(bufnr) then
			return
		end
		local full = vim.b[bufnr].qml_docs_full_lines
		local t = vim.b[bufnr].qml_docs_teaser or teaser
		if not full then
			return
		end
		local again = collapse_first_example(full, t)
		if again then
			write(again, true)
		end
	end, vim.tbl_extend("force", map_opts, { desc = "QML docs: collapse example" }))
end

---@param md string
---@param title string|nil
local function open_md(md, title)
	local full_lines = vim.split(md, "\n", { plain = true })
	-- Collapse before open so treesitter sees a valid ```qml fence on first paint.
	local teaser = example_teaser()
	local show_lines = full_lines
	local collapsed = teaser and collapse_first_example(full_lines, teaser) or nil
	if collapsed then
		show_lines = collapsed
	end

	local want_focus = focus_next
	focus_next = false

	local max_height = math.min(28, math.floor(vim.o.lines * 0.5))
	local bufnr, winnr

	if view_mode() == "side" then
		close_hover_float()
		local cur = vim.api.nvim_get_current_buf()
		local existing = vim.b[cur].lsp_floating_preview
		if existing and vim.api.nvim_win_is_valid(existing) then
			pcall(vim.api.nvim_win_close, existing, true)
		end
		bufnr, winnr = open_side(show_lines, title, want_focus)
		max_height = math.max(5, vim.o.lines - 2)
	else
		close_side()
		local max_width = math.floor(vim.o.columns * 0.6)
		bufnr, winnr = vim.lsp.util.open_floating_preview(show_lines, "markdown", {
			border = "rounded",
			title = title and (" " .. title .. " ") or nil,
			max_width = max_width,
			max_height = max_height,
			focus_id = "qml_docs",
			focus = want_focus,
		})
		float_win = winnr
		if bufnr and winnr and vim.api.nvim_win_is_valid(winnr) then
			-- Global scrolloff=10 fights short floats (cursor snaps / feels stuck).
			vim.wo[winnr].scrolloff = 0
			vim.wo[winnr].sidescrolloff = 0
			vim.b[bufnr].snacks_scroll = false
			bind_dismiss_keys(bufnr)
			if want_focus then
				pcall(vim.api.nvim_set_current_win, winnr)
			end
			vim.api.nvim_create_autocmd("WinClosed", {
				pattern = tostring(winnr),
				once = true,
				callback = function()
					if float_win == winnr then
						float_win = nil
					end
				end,
			})
		end
	end

	if bufnr and winnr and collapsed and teaser then
		setup_example_teaser_keys(bufnr, winnr, max_height, full_lines, teaser)
		vim.schedule(function()
			if vim.api.nvim_win_is_valid(winnr) then
				fit_float_height(winnr, max_height)
			end
		end)
	end

	-- Focus after setup (treesitter / render-markdown / fit). First open used to
	-- lose enter=true when later scheduled work ran; always re-assert.
	if want_focus and winnr then
		vim.schedule(function()
			if vim.api.nvim_win_is_valid(winnr) then
				pcall(vim.api.nvim_set_current_win, winnr)
			end
		end)
	end
end

--- Hover float for a type name. Returns true if shown.
---@param name string|nil
---@return boolean
function M.try_hover(name)
	name = name or word_under_cursor()
	if not name then
		return false
	end
	local md, entry = body_for(name)
	if not md then
		return false
	end
	open_md(present(md, name, entry), name)
	return true
end

--- Flatten LSP hover contents to plain text.
---@param contents any
---@return string
local function contents_text(contents)
	if contents == nil then
		return ""
	end
	if type(contents) == "string" then
		return contents
	end
	if type(contents) == "table" then
		if contents.value then
			return contents.value
		end
		if contents[1] then
			local parts = {}
			for _, c in ipairs(contents) do
				parts[#parts + 1] = type(c) == "string" and c or (c.value or "")
			end
			return table.concat(parts, "\n")
		end
		return ""
	end
	return tostring(contents)
end

--- True when LSP hover is empty, a one-line stub, or the Go server's short
--- type card ("Name - type" / `Name { … }` / one blurb). Those hide real
--- qch pages — treat as miss so local/auto-extract can win.
---@param contents any
---@return boolean
function M.is_stub(contents)
	local text = vim.trim(contents_text(contents) or "")
	if text == "" then
		return true
	end

	if #text < 500 then
		local lower = text:lower()
		if lower:find("%- type") or lower:find("— type") or lower:find("%*%*.*%*%*%s*[—%-]%s*type") then
			return true
		end
		if text:find("{%s*%.%.%.%s*}") then
			return true
		end
	end

	local lines = vim.split(text, "\n", { plain = true })
	local prose = 0
	for _, line in ipairs(lines) do
		local t = vim.trim(line)
		if t ~= "" and not t:match("^%*%*") and not t:match("^_") and not t:match("^```") then
			if not t:match("^[A-Za-z][A-Za-z0-9.]*$") then
				prose = prose + 1
			end
		end
	end
	return prose == 0
end

--- Extract one type from local .qch into qml-docs, then show it.
---@param name string
local function auto_extract(name)
	if miss_cache[name] or inflight[name] then
		return
	end
	if not looks_like_type(name) then
		focus_next = false
		vim.notify("No hover info", vim.log.levels.INFO)
		return
	end
	if vim.fn.filereadable(script) == 0 then
		focus_next = false
		vim.notify("No hover info (missing qch2md.py)", vim.log.levels.WARN)
		return
	end

	inflight[name] = true
	vim.notify("Extracting docs for " .. name .. "…", vim.log.levels.INFO)

	vim.system({ "python3", script, "--types", name, "--json" }, {
		text = true,
		timeout = 30000,
	}, function(obj)
		vim.schedule(function()
			inflight[name] = nil
			local ok_parse, payload = pcall(vim.json.decode, vim.trim(obj.stdout or ""))
			local succeeded = obj.code == 0 and ok_parse and type(payload) == "table" and payload.ok

			if succeeded then
				index = nil
				if M.try_hover(name) then
					return
				end
			end

			miss_cache[name] = true
			focus_next = false
			local err = (ok_parse and payload and payload.error) or "not in local qt6-doc"
			vim.notify("No hover info for '" .. name .. "' (" .. err .. ")", vim.log.levels.INFO)
		end)
	end)
end

--- After LSP miss: try local store, else auto-extract from qch.
local function fallback(name)
	name = name or word_under_cursor()
	if M.try_hover(name) then
		return
	end
	if name then
		auto_extract(name)
	else
		focus_next = false
		vim.notify("No hover info", vim.log.levels.INFO)
	end
end

--- K handler: LSP first (prefer qmlls), then local, then on-demand qch extract.
function M.hover()
	local clients = vim.lsp.get_clients({ bufnr = 0, method = "textDocument/hover" })

	if #clients == 0 then
		fallback()
		return
	end

	local enc = clients[1].offset_encoding or "utf-16"
	local params = vim.lsp.util.make_position_params(0, enc)

	vim.lsp.buf_request_all(0, "textDocument/hover", params, function(results)
		local name = word_under_cursor()

		if name then
			local local_md, entry = body_for(name)
			if local_md then
				local best_lsp
				local best_rank = -1
				for id, res in pairs(results) do
					if res.result and res.result.contents and not M.is_stub(res.result.contents) then
						local client = vim.lsp.get_client_by_id(id)
						local cname = client and client.name or ""
						local rank = (cname:find("qmlls", 1, true) or cname == "qmlls") and 2 or 1
						if rank > best_rank then
							best_lsp = res.result.contents
							best_rank = rank
						end
					end
				end
				local lsp_len = #contents_text(best_lsp)
				if not best_lsp or #local_md >= math.max(lsp_len, 600) then
					open_md(present(local_md, name, entry), name)
					return
				end
			end
		end

		local best
		local best_rank = -1
		for id, res in pairs(results) do
			if res.result and res.result.contents and not M.is_stub(res.result.contents) then
				local client = vim.lsp.get_client_by_id(id)
				local cname = client and client.name or ""
				local rank = (cname:find("qmlls", 1, true) or cname == "qmlls") and 2 or 1
				if rank > best_rank then
					best = res.result
					best_rank = rank
				end
			end
		end

		if best then
			local ms = vim.lsp.util.convert_input_to_markdown_lines(best.contents)
			while ms[1] == "" do
				table.remove(ms, 1)
			end
			while #ms > 0 and ms[#ms] == "" do
				table.remove(ms)
			end
			if not vim.tbl_isempty(ms) then
				open_md(table.concat(ms, "\n"), name)
				return
			end
		end

		fallback(name)
	end)
end

function M.reload()
	index = nil
	load_index()
end

function M.clear_miss_cache()
	miss_cache = {}
end

---@param mode "card"|"raw"|nil
function M.set_style(mode)
	if mode ~= "card" and mode ~= "raw" then
		vim.notify("qml_docs style must be 'card' or 'raw'", vim.log.levels.ERROR)
		return
	end
	vim.g.qml_docs_style = mode
	vim.notify("qml_docs style: " .. mode, vim.log.levels.INFO)
end

function M.toggle_style()
	local next = style() == "card" and "raw" or "card"
	M.set_style(next)
end

function M.get_style()
	return style()
end

---@param mode "float"|"side"|nil
function M.set_view(mode)
	if mode ~= "float" and mode ~= "side" then
		vim.notify("qml_docs view must be 'float' or 'side'", vim.log.levels.ERROR)
		return
	end
	vim.g.qml_docs_view = mode
	if mode == "float" then
		close_side()
	end
	vim.notify("qml_docs view: " .. mode, vim.log.levels.INFO)
end

function M.toggle_view()
	M.set_view(view_mode() == "side" and "float" or "side")
end

function M.get_view()
	return view_mode()
end

function M.close_side()
	close_side()
end

--- True when the side drawer or hover float is visible.
---@return boolean
function M.is_open()
	if side_win and vim.api.nvim_win_is_valid(side_win) then
		return true
	end
	if float_win and vim.api.nvim_win_is_valid(float_win) then
		return true
	end
	for _, win in ipairs(vim.api.nvim_list_wins()) do
		local ok = pcall(vim.api.nvim_win_get_var, win, "qml_docs")
		if ok then
			return true
		end
	end
	return false
end

--- Close side drawer and hover float. Returns true if something closed.
---@return boolean
function M.dismiss()
	local closed = false
	if side_win and vim.api.nvim_win_is_valid(side_win) then
		close_side()
		closed = true
	end
	if float_win and vim.api.nvim_win_is_valid(float_win) then
		close_hover_float()
		closed = true
	else
		local before = vim.api.nvim_list_wins()
		close_hover_float()
		if #vim.api.nvim_list_wins() < #before then
			closed = true
		end
	end
	return closed
end

--- K handler: if open, dismiss; else open side/float and focus it.
function M.toggle()
	if M.is_open() then
		M.dismiss()
		return
	end
	-- Prefer side drawer for toggle (user request: Shift+K = side + focus).
	if view_mode() ~= "side" then
		vim.g.qml_docs_view = "side"
	end
	focus_next = true
	M.hover()
	-- Do not clear focus_next on a timer: first open can be slower than 400ms
	-- (index / LSP). open_md consumes focus_next; failure paths clear it below.
end

---@return string[]
function M.get_sections()
	return sections()
end

-- Exclusive right-side slot: other panels call claim() and we close.
require("side_slot").register("qml_docs", function()
	close_side()
end)

---@return string[]
function M.default_sections()
	return vim.deepcopy(DEFAULT_SECTIONS)
end

--- Set card section order. Only known ids; duplicates dropped. Empty → default.
---@param list string[]
function M.set_sections(list)
	if type(list) ~= "table" then
		vim.notify("qml_docs sections must be a list of ids", vim.log.levels.ERROR)
		return
	end
	local out, seen = {}, {}
	for _, id in ipairs(list) do
		if type(id) == "string" and SECTION_IDS[id] and not seen[id] then
			out[#out + 1] = id
			seen[id] = true
		end
	end
	if #out == 0 then
		vim.g.qml_docs_sections = vim.deepcopy(DEFAULT_SECTIONS)
	else
		vim.g.qml_docs_sections = out
	end
	vim.notify("qml_docs sections: " .. table.concat(sections(), ", "), vim.log.levels.INFO)
end

function M.reset_sections()
	vim.g.qml_docs_sections = vim.deepcopy(DEFAULT_SECTIONS)
	vim.notify("qml_docs sections: default", vim.log.levels.INFO)
end

--- Show or hide one section. When showing a missing id, append it.
---@param id string
function M.toggle_section(id)
	if not SECTION_IDS[id] then
		vim.notify(
			"unknown section '" .. tostring(id) .. "' (want: " .. table.concat(DEFAULT_SECTIONS, ", ") .. ")",
			vim.log.levels.ERROR
		)
		return
	end
	local cur = sections()
	local next_list, found = {}, false
	for _, s in ipairs(cur) do
		if s == id then
			found = true
		else
			next_list[#next_list + 1] = s
		end
	end
	if not found then
		-- Restore default relative order: insert before the next default neighbor.
		local place = #next_list + 1
		local seen = {}
		for _, s in ipairs(next_list) do
			seen[s] = true
		end
		for i, s in ipairs(DEFAULT_SECTIONS) do
			if s == id then
				-- find first default section after id that is still present
				place = #next_list + 1
				for j = i + 1, #DEFAULT_SECTIONS do
					local later = DEFAULT_SECTIONS[j]
					for k, have in ipairs(next_list) do
						if have == later then
							place = k
							break
						end
					end
					if place <= #next_list then
						break
					end
				end
				break
			end
		end
		table.insert(next_list, place, id)
		vim.notify("qml_docs show: " .. id, vim.log.levels.INFO)
	else
		vim.notify("qml_docs hide: " .. id, vim.log.levels.INFO)
	end
	vim.g.qml_docs_sections = next_list
end

---@param key "module"|"inherits"|"cpp"
---@param on boolean|nil  nil = toggle
function M.set_meta(key, on)
	if key ~= "module" and key ~= "inherits" and key ~= "cpp" then
		vim.notify("qml_docs meta key must be module|inherits|cpp", vim.log.levels.ERROR)
		return
	end
	local cur = meta_opts()
	if on == nil then
		cur[key] = not cur[key]
	else
		cur[key] = not not on
	end
	vim.g.qml_docs_meta = cur
	vim.notify(
		string.format("qml_docs meta: module=%s inherits=%s cpp=%s", tostring(cur.module), tostring(cur.inherits), tostring(cur.cpp)),
		vim.log.levels.INFO
	)
end

vim.api.nvim_create_user_command("QmlDocsStyle", function(opts)
	local arg = opts.args
	if arg == "" or arg == "toggle" then
		M.toggle_style()
	else
		M.set_style(arg)
	end
end, {
	nargs = "?",
	complete = function()
		return { "card", "raw", "toggle" }
	end,
	desc = "QML local docs layout: card | raw | toggle",
})

vim.api.nvim_create_user_command("QmlDocsView", function(opts)
	local arg = opts.args
	if arg == "" or arg == "toggle" then
		M.toggle_view()
	elseif arg == "show" then
		vim.notify("qml_docs view: " .. view_mode(), vim.log.levels.INFO)
	else
		M.set_view(arg)
	end
end, {
	nargs = "?",
	complete = function()
		return { "float", "side", "toggle", "show" }
	end,
	desc = "QML docs view: float | side | toggle",
})

vim.api.nvim_create_user_command("QmlDocsSections", function(opts)
	local args = vim.split(opts.args or "", "%s+", { trimempty = true })
	local cmd = args[1] or "show"
	if cmd == "show" or cmd == "" then
		vim.notify("qml_docs sections: " .. table.concat(sections(), ", "), vim.log.levels.INFO)
	elseif cmd == "reset" or cmd == "default" then
		M.reset_sections()
	elseif cmd == "toggle" and args[2] then
		M.toggle_section(args[2])
	elseif cmd == "set" then
		local list = {}
		for i = 2, #args do
			list[#list + 1] = args[i]
		end
		M.set_sections(list)
	elseif SECTION_IDS[cmd] and args[2] == nil then
		-- `:QmlDocsSections description` → toggle
		M.toggle_section(cmd)
	else
		vim.notify(
			"QmlDocsSections: show | reset | toggle <id> | set <ids…> | <id>",
			vim.log.levels.ERROR
		)
	end
end, {
	nargs = "*",
	complete = function(arglead, cmdline, _)
		local parts = vim.split(cmdline, "%s+", { trimempty = true })
		-- :QmlDocsSections <cmd>
		if #parts <= 2 and not cmdline:match("%s+$") and #parts == 1 then
			return vim.tbl_filter(function(s)
				return s:find(arglead, 1, true) == 1
			end, { "show", "reset", "toggle", "set", unpack(DEFAULT_SECTIONS) })
		end
		local cmd = parts[2]
		if cmd == "toggle" or cmd == "set" or SECTION_IDS[cmd] or cmd == nil then
			return vim.tbl_filter(function(s)
				return SECTION_IDS[s] and s:find(arglead, 1, true) == 1
			end, DEFAULT_SECTIONS)
		end
		if #parts == 2 and not cmdline:match("%s+$") then
			return vim.tbl_filter(function(s)
				return s:find(arglead, 1, true) == 1
			end, { "show", "reset", "toggle", "set", unpack(DEFAULT_SECTIONS) })
		end
		return vim.tbl_filter(function(s)
			return SECTION_IDS[s] and s:find(arglead, 1, true) == 1
		end, DEFAULT_SECTIONS)
	end,
	desc = "QML card sections: show | reset | toggle <id> | set <ids…>",
})

vim.api.nvim_create_user_command("QmlDocsMeta", function(opts)
	local args = vim.split(opts.args or "", "%s+", { trimempty = true })
	local key = args[1]
	if not key or key == "show" then
		local m = meta_opts()
		vim.notify(
			string.format("qml_docs meta: module=%s inherits=%s cpp=%s", tostring(m.module), tostring(m.inherits), tostring(m.cpp)),
			vim.log.levels.INFO
		)
		return
	end
	if key ~= "module" and key ~= "inherits" and key ~= "cpp" then
		vim.notify("QmlDocsMeta: show | module|inherits|cpp [on|off]", vim.log.levels.ERROR)
		return
	end
	local val = args[2]
	if val == "on" or val == "true" or val == "1" then
		M.set_meta(key, true)
	elseif val == "off" or val == "false" or val == "0" then
		M.set_meta(key, false)
	else
		M.set_meta(key, nil)
	end
end, {
	nargs = "*",
	complete = function(arglead, cmdline, _)
		local parts = vim.split(cmdline, "%s+", { trimempty = true })
		if #parts <= 2 and not (cmdline:match("%s+$") and #parts >= 2) then
			return vim.tbl_filter(function(s)
				return s:find(arglead, 1, true) == 1
			end, { "show", "module", "inherits", "cpp" })
		end
		return vim.tbl_filter(function(s)
			return s:find(arglead, 1, true) == 1
		end, { "on", "off" })
	end,
	desc = "QML card meta chips: show | module|inherits|cpp [on|off]",
})

return M
