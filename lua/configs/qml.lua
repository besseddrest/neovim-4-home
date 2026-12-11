-- QML / Quickshell completion only (never runs for other filetypes).
-- Class items expand to Type { … } with required-property stubs.
-- Module-kind singletons (Pipewire, Networking) get import only — no body.
-- Missing imports are inserted at the top of the file after accept (not via
-- additionalTextEdits — those were landing at EOF and duplicating on resolve).

local M = {}

local Kind = vim.lsp.protocol.CompletionItemKind
local Class = Kind.Class
local Module = Kind.Module
local Enum = Kind.Enum
local EnumMember = Kind.EnumMember
local Property = Kind.Property
local Field = Kind.Field
local Method = Kind.Method
local Function = Kind.Function
local Keyword = Kind.Keyword
local Value = Kind.Value
local Constant = Kind.Constant
local Color = Kind.Color
local Snippet = vim.lsp.protocol.InsertTextFormat.Snippet
local SnippetKind = Kind.Snippet

--- Completion contexts (mirrors the Go qml-language-server line heuristics).
M.CTX_IMPORT = "import"
M.CTX_MEMBER = "member" -- after `.`
M.CTX_VALUE = "value" -- after `:` (binding value / enum expected)
M.CTX_TYPE = "type" -- type name position
M.CTX_BODY = "body" -- object body / default

--- True only for QML buffers. All public entry points gate on this.
function M.is_qml_buf(bufnr)
	bufnr = bufnr or 0
	local ft = vim.bo[bufnr].filetype
	return ft == "qml" or ft == "qmljs"
end

--- Normalize kind to the LSP numeric id (blink may pass a name string).
function M.kind_of(item)
	if not item then
		return nil
	end
	local kind = item.kind
	if type(kind) == "number" then
		return kind
	end
	if type(kind) == "string" then
		return vim.lsp.protocol.CompletionItemKind[kind]
			or ({ Class = Class, Module = Module })[kind]
	end
	return nil
end

function M.is_class_kind(item)
	return M.kind_of(item) == Class
end

function M.is_module_kind(item)
	return M.kind_of(item) == Module
end

--- Class (creatable) or Module (Quickshell singleton). Full module-path labels
--- like "Quickshell.Services.Pipewire" are modules-for-import, not types.
function M.is_type_item(item)
	if not item then
		return false
	end
	local kind = M.kind_of(item)
	if kind ~= Class and kind ~= Module then
		return false
	end
	local label = item.label or ""
	-- Dotted labels are import module names, not instantiable / singleton types.
	if label:find(".", 1, true) then
		return false
	end
	return true
end

--- Typed prefix vs label: prefer startswith, allow mid-label from 3 chars.
function M.label_matches_prefix(label, prefix)
	if not prefix or prefix == "" then
		return true
	end
	label = (label or ""):lower()
	prefix = prefix:lower()
	if label:sub(1, #prefix) == prefix then
		return true
	end
	if #prefix >= 3 and label:find(prefix, 1, true) then
		return true
	end
	return false
end

local defaults = {
	string = '""',
	url = '""',
	int = "0",
	real = "0",
	double = "0",
	number = "0",
	bool = "false",
	boolean = "false",
	color = '"#ffffff"',
	var = "null",
	-- C++ qmltypes names
	QString = '""',
	QUrl = '""',
	QColor = '"#ffffff"',
	QVariant = "null",
	float = "0",
	qreal = "0",
	uint = "0",
	qlonglong = "0",
}

-- module → type → { { name, type }, ... }
local qmltypes_cache = {}

-- path → { mtime = number, props = { { type, name }, ... } }
local workspace_props_cache = {}

local function qml_import_roots()
	local roots = {
		"/usr/lib/qt6/qml",
		"/usr/lib/qt5/qml",
	}
	local env = vim.env.QML2_IMPORT_PATH or vim.env.QML_IMPORT_PATH
	if env and env ~= "" then
		for part in env:gmatch("[^:]+") do
			roots[#roots + 1] = part
		end
	end
	return roots
end

--- Map "QtQuick.Templates" → directory under a qml import root.
local function module_dir(module)
	local rel = module:gsub("%.", "/")
	for _, root in ipairs(qml_import_roots()) do
		local dir = root .. "/" .. rel
		if vim.fn.isdirectory(dir) == 1 then
			return dir
		end
	end
	return nil
end

--- Resolve the .qmltypes file for a module (via qmldir typeinfo, else first *.qmltypes).
function M.qmltypes_path(module)
	local dir = module_dir(module)
	if not dir then
		return nil
	end
	local qmldir = dir .. "/qmldir"
	if vim.fn.filereadable(qmldir) == 1 then
		for _, line in ipairs(vim.fn.readfile(qmldir)) do
			local info = line:match("^typeinfo%s+(%S+)")
			if info then
				local path = dir .. "/" .. info
				if vim.fn.filereadable(path) == 1 then
					return path
				end
			end
		end
	end
	local found = vim.fn.glob(dir .. "/*.qmltypes", false, true)
	if type(found) == "table" and found[1] then
		return found[1]
	end
	return nil
end

--- Normalize a qmltypes C++ type name to a stub default key.
local function default_for_type(typ)
	if not typ or typ == "" then
		return "null"
	end
	if defaults[typ] then
		return defaults[typ]
	end
	local lower = typ:lower()
	if defaults[lower] then
		return defaults[lower]
	end
	-- Pointers / QObject subclasses / unknown → null
	return "null"
end

local function brace_delta(line)
	local open = select(2, line:gsub("{", "{"))
	local close = select(2, line:gsub("}", "}"))
	return open - close
end

--- Parse every Component in a qmltypes file that has isRequired properties.
--- Returns map: exportName → list of { name, type }.
function M.parse_qmltypes_required(path)
	if not path or vim.fn.filereadable(path) == 0 then
		return {}
	end
	local lines = vim.fn.readfile(path)
	local by_export = {}

	local i = 1
	while i <= #lines do
		if not lines[i]:match("^%s*Component%s*{") then
			i = i + 1
			goto continue
		end

		local exports, props = {}, {}
		local depth = 1
		i = i + 1

		while i <= #lines and depth > 0 do
			local line = lines[i]

			-- Nested Property block: read fully, then apply its net brace delta once.
			if line:match("^%s*Property%s*{") then
				local pname, ptype, required = nil, nil, false
				local start = i
				local pd = 0
				while i <= #lines do
					local pl = lines[i]
					pd = pd + brace_delta(pl)
					local n = pl:match('name:%s*"([^"]+)"')
					if n and not pname then
						pname = n
					end
					local t = pl:match('type:%s*"([^"]+)"')
					if t and not ptype then
						ptype = t
					end
					if pl:match("isRequired:%s*true") then
						required = true
					end
					i = i + 1
					if i > start and pd <= 0 then
						break
					end
				end
				depth = depth + pd -- Property net is 0; Component depth unchanged
				if required and pname then
					props[#props + 1] = { name = pname, type = ptype or "var" }
				end
				goto continue_inner
			end

			-- exports: [ "Module/Name ver", ... ]
			if line:match("exports:") then
				local k = i
				while k <= #lines do
					for exp in lines[k]:gmatch('"([^"]+)"') do
						local name = exp:match("/([%w_]+)%s") or exp:match("/([%w_]+)$")
						if name then
							exports[#exports + 1] = name
						end
					end
					if lines[k]:match("%]") then
						break
					end
					k = k + 1
				end
			end

			depth = depth + brace_delta(line)
			i = i + 1
			::continue_inner::
		end

		if #props > 0 then
			-- Deduplicate export names (same type listed at multiple revisions).
			local seen = {}
			for _, exp in ipairs(exports) do
				if not seen[exp] then
					seen[exp] = true
					by_export[exp] = props
				end
			end
		end

		::continue::
	end
	return by_export
end

--- Required props for a module type, cached per qmltypes file.
function M.required_props_from_module(module, type_name)
	if not module or not type_name then
		return {}
	end
	local cache_key = module
	if not qmltypes_cache[cache_key] then
		local path = M.qmltypes_path(module)
		qmltypes_cache[cache_key] = path and M.parse_qmltypes_required(path) or {}
	end
	return qmltypes_cache[cache_key][type_name] or {}
end

--- @return string|nil module, string|nil rel_path
function M.parse_detail(detail)
	if not detail or detail == "" then
		return nil, nil
	end
	-- Go server uses an em-dash (—) between module and description.
	local left, right = detail:match("^(.-)%s*[—%-–]+%s*(.*)$")
	if not left then
		return nil, nil
	end
	left = vim.trim(left)
	right = vim.trim(right or "")
	if left == "workspace component" then
		return nil, right ~= "" and right or nil
	end
	if left:match("^[%w%.]+$") then
		return left, nil
	end
	return nil, nil
end

--- Resolve module / workspace path from a completion item (stashed or detail).
function M.item_import_target(item)
	if not item then
		return nil, nil
	end
	local module, rel = item._qml_module, item._qml_rel
	if module or rel then
		return module, rel
	end
	module, rel = M.parse_detail(item.detail)
	if module or rel then
		return module, rel
	end
	-- Fallback: transform stashes the module path in the menu description.
	local desc = item.labelDetails and item.labelDetails.description
	if desc and desc:match("^[%w%.]+$") and desc:find(".", 1, true) then
		return desc, nil
	end
	return nil, nil
end

--- True when accept should insert a missing import for this item.
function M.should_import_on_accept(item, line_before)
	if not M.is_type_item(item) then
		return false
	end
	-- Already writing an import line — LSP inserts the module name in place.
	if line_before and line_before:match("^%s*import%s") then
		return false
	end
	local module, rel = M.item_import_target(item)
	return module ~= nil or rel ~= nil
end

--- Don't expand when the type name is used as a type annotation.
function M.should_expand_class(line_before)
	if line_before:match("^%s*import%s") then
		return false
	end
	if line_before:match(":%s*[%w_]*$") then
		return false
	end
	if line_before:match("%f[%w]property%s+[%w_%.]*$") then
		return false
	end
	if line_before:match("%f[%w]as%s+[%w_]*$") then
		return false
	end
	return true
end

--- Keyword immediately before the cursor (typed prefix for ranking).
--- cursor[2] is 0-indexed byte col (= length of text before cursor for ASCII).
function M.typed_prefix(ctx)
	local line = ctx.line or ""
	local before = line:sub(1, ctx.cursor[2] or 0)
	return before:match("([%w_]+)$") or ""
end

--- Detect what the cursor position expects (import / member / value / type / body).
--- Value context is where enums and constants should rank first.
function M.completion_context(line, col)
	line = line or ""
	if col > #line then
		col = #line
	end
	local before = line:sub(1, col)
	local trimmed = before:match("^%s*(.*)$") or before

	if trimmed:match("^import%s") or trimmed == "import" then
		return M.CTX_IMPORT
	end

	-- Last non-space before cursor decides member vs value.
	for i = #before, 1, -1 do
		local c = before:sub(i, i)
		if c ~= " " and c ~= "\t" then
			if c == "." then
				return M.CTX_MEMBER
			end
			if c == ":" then
				return M.CTX_VALUE
			end
			break
		end
	end

	if trimmed == "" then
		return M.CTX_BODY
	end

	-- Leading uppercase token → type name (Rectangle, Pipewire, …).
	local token = trimmed:match("^([%w_%.]+)$") or trimmed:match("([%w_]+)$")
	if token and token:match("^%u") then
		return M.CTX_TYPE
	end

	return M.CTX_BODY
end

--- Kind boost for the current context. Positive = prefer, negative = demote.
function M.kind_context_boost(kind, context)
	if not kind then
		return 0
	end
	if context == M.CTX_VALUE then
		-- Binding value: enums and constants first, types last.
		if kind == Enum or kind == EnumMember then
			return 25
		end
		if kind == Value or kind == Constant or kind == Color then
			return 18
		end
		if kind == Keyword then
			return 8 -- true/false/null-ish
		end
		if kind == Class or kind == Module then
			return -8
		end
		return 0
	end
	if context == M.CTX_TYPE then
		if kind == Class or kind == Module then
			return 20
		end
		if kind == Enum then
			return 6 -- enum type name as annotation sometimes
		end
		if kind == Property or kind == Field or kind == EnumMember then
			return -10
		end
		return 0
	end
	if context == M.CTX_MEMBER then
		if kind == Property or kind == Field or kind == Method or kind == Function then
			return 18
		end
		if kind == EnumMember then
			return 22 -- SomeEnum.Value
		end
		if kind == Class or kind == Module then
			return -6
		end
		return 0
	end
	if context == M.CTX_IMPORT then
		if kind == Module then
			return 20
		end
		if kind == Class or kind == Enum then
			return -12
		end
		return 0
	end
	-- body / default: child types and properties both valid
	if kind == Class or kind == Module then
		return 8
	end
	if kind == Property or kind == Field or kind == Keyword then
		return 6
	end
	if kind == SnippetKind then
		return 4
	end
	if kind == Enum or kind == EnumMember then
		return 2
	end
	return 0
end

--- Live sort key for kind-vs-context (used from blink fuzzy.sorts).
function M.kind_context_rank(item, context)
	return M.kind_context_boost(M.kind_of(item), context)
end

local function project_root(bufnr)
	for _, client in ipairs(vim.lsp.get_clients({ bufnr = bufnr })) do
		if client.root_dir and client.root_dir ~= "" then
			return client.root_dir
		end
	end
	return vim.fn.getcwd()
end

--- Demote workspace hits from a sibling shell when LSP root is a multi-shell tree.
local function foreign_workspace_penalty(bufnr, rel)
	if not rel or rel == "" then
		return 0
	end
	local first = rel:match("^([^/]+)")
	if not first or first == "." or first == "components" or first == "modules" then
		return 0
	end
	local root = project_root(bufnr)
	if not root or root == "" then
		return 0
	end
	-- rel is "caelestia-shell/..." while root is the monorepo that holds many shells.
	local sibling_shell = root .. "/" .. first .. "/shell.qml"
	if vim.fn.filereadable(sibling_shell) == 0 then
		return 0
	end
	local buf = vim.api.nvim_buf_get_name(bufnr)
	if buf:find("/" .. first .. "/", 1, true) then
		return 0
	end
	return -18
end

--- Boost by cursor context (enum-in-value, class-in-type, …), prefix match,
--- and Quickshell module. Sets sortText for blink's secondary sort.
--- Idempotent: stores the original offset once, recomputes from that base.
--- @param context string|nil from M.completion_context; computed if nil
function M.score_item(ctx, item, module, rel, context)
	local base = item._qml_base_offset
	if not base then
		base = item.score_offset or 0
		item._qml_base_offset = base
	end
	local offset = base
	local prefix = M.typed_prefix(ctx):lower()
	local label = (item.label or ""):lower()
	context = context or M.completion_context(ctx.line, ctx.cursor[2])
	-- sortText tiers: 0 exact, 1 prefix, 2 contains, 3 context-fit, 4 Quickshell, 5 rest, 6 foreign
	local tier = "5"

	local kind_boost = M.kind_context_boost(M.kind_of(item), context)
	offset = offset + kind_boost
	if kind_boost >= 15 then
		tier = "3"
	end

	if module then
		if module:match("^Quickshell") then
			offset = offset + 15
			if tier > "4" then
				tier = "4"
			end
		elseif module:match("^Qt") then
			offset = offset + 4
		end
	end
	if rel then
		offset = offset - 2 + foreign_workspace_penalty(ctx.bufnr, rel)
		tier = "6"
	end
	if prefix ~= "" then
		if label == prefix then
			offset = offset + 40
			tier = "0"
		elseif #prefix >= 2 and label:sub(1, #prefix) == prefix then
			offset = offset + 30
			tier = "1"
		elseif #prefix >= 3 and label:find(prefix, 1, true) then
			offset = offset + 12
			tier = "2"
		end
	end
	-- Prefer creatable Class slightly over Module singleton when scores tie.
	if M.is_class_kind(item) and module then
		offset = offset + 1
	end
	item.score_offset = offset
	item.filterText = item.label
	item.sortText = tier .. (item.label or "")
	item._qml_context = context
end

--- True when a `{` body already follows the completion point (same line or next).
--- Stops re-accepting a partially deleted type name from nesting another expand.
function M.already_has_body(ctx)
	local col = ctx.cursor[2] -- 0-indexed
	local after = (ctx.line or ""):sub(col + 1)
	-- leftover id chars then `{`, e.g. cursor mid-"TreeViewDelegate {"
	if after:match("^[%w_]*%s*{") then
		return true
	end
	-- type on its own line; `{` on the next non-blank line
	if after:match("^[%w_]*%s*$") and ctx.bufnr and vim.api.nvim_buf_is_valid(ctx.bufnr) then
		-- blink cursor: row 1-indexed, col 0-indexed → next lines start at row (0-indexed)
		local lines = vim.api.nvim_buf_get_lines(ctx.bufnr, ctx.cursor[1], ctx.cursor[1] + 3, false)
		for _, line in ipairs(lines) do
			if not line:match("^%s*$") then
				return line:match("^%s*{") ~= nil
			end
		end
	end
	return false
end

--- Parse `required property <type> <name>` from a workspace component file.
--- Cached per path + mtime so transform_items does not reread on every keystroke.
function M.required_props(bufnr, rel_path)
	if not rel_path or rel_path == "" then
		return {}
	end
	local path = project_root(bufnr) .. "/" .. rel_path
	if vim.fn.filereadable(path) == 0 then
		return {}
	end
	local stat = vim.uv.fs_stat(path)
	local mtime = stat and (stat.mtime.sec * 1e9 + stat.mtime.nsec) or 0
	local cached = workspace_props_cache[path]
	if cached and cached.mtime == mtime then
		return cached.props
	end
	local props = {}
	for _, line in ipairs(vim.fn.readfile(path)) do
		local typ, name = line:match("^%s*required%s+property%s+([%w%.]+)%s+([%w_]+)")
		if typ and name then
			props[#props + 1] = { type = typ, name = name }
		end
	end
	workspace_props_cache[path] = { mtime = mtime, props = props }
	return props
end

--- Scan whole buffer for existing imports (module name or "path").
function M.existing_imports(bufnr)
	local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
	local modules, paths = {}, {}
	local last_import_0 = -1 -- 0-indexed line of last import, or -1
	local last_pragma_0 = -1
	for i, line in ipairs(lines) do
		local idx = i - 1
		if line:match("^%s*pragma") then
			last_pragma_0 = idx
		end
		local mod = line:match("^%s*import%s+([%w%.]+)")
		if mod then
			modules[mod] = true
			last_import_0 = idx
		end
		local p = line:match('^%s*import%s+"([^"]+)"')
		if p then
			paths[p] = true
			last_import_0 = idx
		end
	end
	return modules, paths, last_import_0, last_pragma_0
end

--- Import line to insert, or nil if already present.
function M.import_line(bufnr, module, rel_path)
	local modules, paths = M.existing_imports(bufnr)
	if module then
		if modules[module] then
			return nil
		end
		return "import " .. module
	end
	if rel_path then
		local dir = rel_path:match("^(.+)/[^/]+%.qml$") or "."
		if paths[dir] then
			return nil
		end
		return 'import "' .. dir .. '"'
	end
	return nil
end

--- Insert import after the last import (or after pragmas, or at top).
--- Uses nvim_buf_set_lines — never LSP additionalTextEdits.
--- @return boolean applied, integer lines_inserted
function M.apply_import(bufnr, module, rel_path)
	if not M.is_qml_buf(bufnr) then
		return false, 0
	end
	local line = M.import_line(bufnr, module, rel_path)
	if not line then
		return false, 0
	end

	local _, _, last_import_0, last_pragma_0 = M.existing_imports(bufnr)
	-- Insert *after* this 0-indexed line → set_lines at row+1
	local after = last_import_0
	if after < 0 then
		after = last_pragma_0
	end
	local row = after + 1 -- 0-indexed row to insert at (push existing down)
	if row < 0 then
		row = 0
	end

	-- Join to the previous undo block so one `u` undoes type + import together.
	-- pcall: undojoin fails with E790 when there is no previous change.
	pcall(vim.cmd, "undojoin")
	vim.api.nvim_buf_set_lines(bufnr, row, row, false, { line })
	return true, 1
end

function M.build_snippet(label, props)
	local parts = { label .. " {" }
	local n = 1
	for _, p in ipairs(props) do
		local def = default_for_type(p.type)
		parts[#parts + 1] = string.format("\t%s: ${%d:%s}", p.name, n, def)
		n = n + 1
	end
	parts[#parts + 1] = "\t$0"
	parts[#parts + 1] = "}"
	return table.concat(parts, "\n")
end

--- Resolve required props: workspace .qml source first, else module qmltypes.
function M.props_for_class(bufnr, label, module, rel)
	if rel then
		local props = M.required_props(bufnr, rel)
		if #props > 0 then
			return props
		end
	end
	if module and label then
		return M.required_props_from_module(module, label)
	end
	return {}
end

local function dedupe(items)
	local best, order = {}, {}
	for _, item in ipairs(items) do
		local key = tostring(item.kind or 0) .. "\0" .. (item.label or "")
		local prev = best[key]
		if not prev then
			best[key] = item
			order[#order + 1] = key
		else
			-- Prefer system module detail over workspace when labels collide.
			local _, prev_rel = M.parse_detail(prev.detail)
			local new_mod, new_rel = M.parse_detail(item.detail)
			if prev_rel and new_mod and not new_rel then
				best[key] = item
			elseif #(item.detail or "") > #(prev.detail or "") and not (new_rel and not prev_rel) then
				best[key] = item
			end
		end
	end
	local out = {}
	for _, key in ipairs(order) do
		out[#out + 1] = best[key]
	end
	return out
end

-- Kits that flood CMP and are unused in normal Quickshell work.
-- "QtQuick3D and down" from /usr/lib/qt6/qml + other heavy noise.
-- Override: vim.g.qml_cmp_exclude_modules = { "^QtQuick3D" } or false to disable.
local default_exclude_modules = {
	"^QtQuick3D",
	"^QtGraphs",
	"^QtWebEngine",
	"^QtWebChannel",
	"^QtTextToSpeech",
	"^QtPositioning",
	"^QtTest",
	"^Qt5Compat",
	"^Qt%.labs",
	"^QmlTime",
	"^QMLTermWidget",
	"^SddmComponents",
	"^SSO",
	"^org%.kde",
}

function M.exclude_module_patterns()
	local g = vim.g.qml_cmp_exclude_modules
	if g == false then
		return {}
	end
	if type(g) == "table" then
		return g
	end
	return default_exclude_modules
end

--- True when this module (or import label) should be dropped from CMP.
function M.module_excluded(module)
	if not module or module == "" then
		return false
	end
	for _, pat in ipairs(M.exclude_module_patterns()) do
		if module:match(pat) then
			return true
		end
	end
	return false
end

--- Resolve a module string from an item for exclusion checks.
function M.item_module(item)
	if not item then
		return nil
	end
	if item._qml_module then
		return item._qml_module
	end
	local module = select(1, M.parse_detail(item.detail))
	if module then
		return module
	end
	local desc = item.labelDetails and item.labelDetails.description
	if desc and desc:match("^[%w%.]+$") then
		return desc
	end
	-- Import completions often use the full module path as the label.
	local label = item.label or ""
	if label:find(".", 1, true) and label:match("^[%w%.]+$") then
		return label
	end
	return nil
end

--- blink.cmp transform_items: type items get module labels + ranking.
--- Class (non-singleton) may expand to a body snippet. Import on accept.
--- No hard prefix drop: blink reuses the list while typing; drop+typos=0
--- emptied the menu at "Pipew". Ranking is score_offset + live fuzzy sorts.
function M.transform_items(ctx, items)
	if not M.is_qml_buf(ctx.bufnr) then
		return items
	end
	if vim.g.qml_expand_on_accept == false then
		return dedupe(items)
	end

	local col = ctx.cursor[2] or 0
	local line_before = ctx.line:sub(1, col)
	local expand = M.should_expand_class(line_before) and not M.already_has_body(ctx)
	local context = M.completion_context(ctx.line, col)
	items = dedupe(items)

	local out = {}
	local kept_pw = false
	for _, item in ipairs(items) do
		-- Drop QtQuick3D / Graphs / WebEngine / kde / … before other filters.
		if M.module_excluded(M.item_module(item)) then
			goto continue
		end

		if M.is_type_item(item) then
			local module, rel = M.parse_detail(item.detail)
			if M.module_excluded(module) then
				goto continue
			end
			item.labelDetails = item.labelDetails or {}
			if module then
				item.labelDetails.description = module
			elseif rel then
				-- Show leaf path so foreign shells are obvious in the menu.
				item.labelDetails.description = rel:match("([^/]+/[^/]+)$") or "workspace"
			end

			-- Stash for accept-time import. Custom field; blink ignores unknown keys.
			item._qml_module = module
			item._qml_rel = rel

			M.score_item(ctx, item, module, rel, context)

			-- Body expand only for creatable Class. Singletons are Module kind
			-- and are referenced as Pipewire.nodes, not Pipewire { }.
			if expand and M.is_class_kind(item) and context ~= M.CTX_VALUE then
				-- Only set snippet once so resolve/re-transform doesn't stack.
				if item.insertTextFormat ~= Snippet then
					local props = M.props_for_class(ctx.bufnr, item.label, module, rel)
					item.insertText = M.build_snippet(item.label, props)
					item.insertTextFormat = Snippet
					item.textEdit = nil
					-- Never use additionalTextEdits for imports.
					item.additionalTextEdits = nil
				end
			elseif M.is_module_kind(item) then
				-- Strip any mistaken body/import edits from the server.
				item.additionalTextEdits = nil
			end

			if item.label == "Pipewire" then
				kept_pw = true
			end
			out[#out + 1] = item
		else
			-- Enums, properties, keywords: still get context + prefix scoring.
			local module = select(1, M.parse_detail(item.detail))
			if M.module_excluded(module) then
				goto continue
			end
			M.score_item(ctx, item, module, nil, context)
			out[#out + 1] = item
		end
		::continue::
	end

	if vim.g.qml_cmp_debug then
		local prefix = M.typed_prefix(ctx)
		local f = io.open("/tmp/opencode/qml-cmp.log", "a")
		if f then
			f:write(
				string.format(
					"%s prefix=%q in=%d out=%d ctx=%s pipewire=%s\n",
					os.date("%H:%M:%S"),
					prefix,
					#items,
					#out,
					context,
					tostring(kept_pw)
				)
			)
			f:close()
		end
	end

	return out
end

--- Call from blink accept path: after the item is inserted, add a missing import.
--- Does not touch pragmas — Bound vs Singleton is a file-level choice, not inferred.
function M.ensure_import_on_accept(item)
	if vim.g.qml_expand_on_accept == false then
		return
	end
	local bufnr = vim.api.nvim_get_current_buf()
	if not M.is_qml_buf(bufnr) then
		return
	end
	if not M.is_type_item(item) then
		return
	end
	local row = vim.api.nvim_win_get_cursor(0)[1]
	local line = vim.api.nvim_buf_get_lines(bufnr, row - 1, row, false)[1] or ""
	if line:match("^%s*import%s") then
		return
	end
	local module, rel = M.item_import_target(item)
	if not module and not rel then
		return
	end
	-- Defer so snippet expansion finishes first.
	vim.schedule(function()
		if not vim.api.nvim_buf_is_valid(bufnr) then
			return
		end
		local win = vim.api.nvim_get_current_win()
		local cursor = vim.api.nvim_win_get_cursor(win)
		local _, _, last_import_0, last_pragma_0 = M.existing_imports(bufnr)
		local after = last_import_0 >= 0 and last_import_0 or last_pragma_0
		local insert_row = after + 1
		if insert_row < 0 then
			insert_row = 0
		end
		if not M.apply_import(bufnr, module, rel) then
			return
		end
		if insert_row < cursor[1] then
			pcall(vim.api.nvim_win_set_cursor, win, { cursor[1] + 1, cursor[2] })
		end
	end)
end

return M
