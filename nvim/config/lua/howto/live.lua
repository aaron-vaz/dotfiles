-- Keymaps of the running Neovim that have a description (global maps only).
local spell = require("howto.spell")

local M = {}

local MODES = { "n", "x", "i", "o" }

--- Show the leader key as <leader>.
---@param lhs string
---@return string
local function display(lhs)
	local leader = vim.g.mapleader or "\\"
	if lhs:sub(1, #leader) == leader and #lhs > #leader then
		return "<leader>" .. lhs:sub(#leader + 1)
	end
	if leader == " " and lhs:sub(1, 7) == "<Space>" and #lhs > 7 then
		return "<leader>" .. lhs:sub(8)
	end
	return lhs
end

---@param skip table<string, boolean> "mode:canonical keys" that hand-written entries cover
---@return table[]
function M.items(skip)
	local by_key, order = {}, {}
	for _, mode in ipairs(MODES) do
		for _, map in ipairs(vim.api.nvim_get_keymap(mode)) do
			local desc = map.desc
			local usable = desc
				and desc ~= ""
				and desc ~= "which_key_ignore"
				and not map.lhs:find("<Plug>", 1, true)
				and not map.lhs:find("<SNR>", 1, true)
			local canon = usable and spell.canon(map.lhs)
			if canon and not skip[mode .. ":" .. canon] then
				local key = canon .. "\0" .. desc
				local item = by_key[key]
				if not item then
					item = { title = desc, keys = display(map.lhs), raw = map.lhs, mode = "", canon = canon }
					by_key[key] = item
					order[#order + 1] = item
				end
				item.mode = item.mode .. mode
			end
		end
	end
	table.sort(order, function(a, b)
		if a.keys ~= b.keys then
			return a.keys < b.keys
		end
		return a.title < b.title
	end)
	return order
end

return M
