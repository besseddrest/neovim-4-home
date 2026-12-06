-- Exclusive right-side occupant. Only one "side" plugin at a time.
-- claim("id") closes every other registered owner, then marks id active.
-- dismiss_all() closes everyone (Esc / q from hover).

local M = {}

---@type table<string, fun()>
local closers = {}
---@type string|nil
local active --- current owner id

--- Register a side panel. closer() must be safe to call when already closed.
---@param id string
---@param closer fun()
function M.register(id, closer)
	if type(id) ~= "string" or id == "" or type(closer) ~= "function" then
		return
	end
	closers[id] = closer
end

function M.unregister(id)
	closers[id] = nil
	if active == id then
		active = nil
	end
end

---@return string|nil
function M.active()
	return active
end

--- Close every side except `id`, then set active = id.
---@param id string
function M.claim(id)
	for other, closer in pairs(closers) do
		if other ~= id then
			pcall(closer)
		end
	end
	active = id
end

--- Close one owner (and clear active if it was them).
---@param id string
function M.release(id)
	local closer = closers[id]
	if closer then
		pcall(closer)
	end
	if active == id then
		active = nil
	end
end

--- Mark owner gone without calling closer (owner closed itself).
---@param id string
function M.clear(id)
	if active == id then
		active = nil
	end
end

--- Close every registered side panel.
function M.dismiss_all()
	for _, closer in pairs(closers) do
		pcall(closer)
	end
	active = nil
end

--- Close right-docked editor floats that are not `keep_win` (belt + suspenders).
---@param keep_win integer|nil
function M.close_right_floats(keep_win)
	local cols = vim.o.columns
	for _, win in ipairs(vim.api.nvim_list_wins()) do
		if win ~= keep_win and vim.api.nvim_win_is_valid(win) then
			local cfg = vim.api.nvim_win_get_config(win)
			if cfg.relative == "editor" and type(cfg.width) == "number" then
				local w = cfg.width
				local col = type(cfg.col) == "number" and cfg.col or 0
				-- Right half: sits on the right edge or covers most of the right side.
				local right_edge = col + w
				local is_right = right_edge >= cols - 3 or (col >= math.floor(cols * 0.45) and w >= math.floor(cols * 0.25))
				if is_right then
					pcall(vim.api.nvim_win_close, win, true)
				end
			end
		end
	end
end

return M
