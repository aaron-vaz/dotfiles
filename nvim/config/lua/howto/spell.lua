-- Turn Vim key notation into plain words: "<leader>ff" -> "Space, then f, then f".
local M = {}

local NAMED = {
	cr = "Enter",
	enter = "Enter",
	["return"] = "Enter",
	nl = "Enter",
	bs = "Backspace",
	esc = "Escape",
	tab = "Tab",
	space = "Space",
	leader = "Space",
	localleader = "\\ (backslash)",
	del = "Delete",
	up = "Up arrow",
	down = "Down arrow",
	left = "Left arrow",
	right = "Right arrow",
	home = "Home",
	["end"] = "End",
	pageup = "Page Up",
	pagedown = "Page Down",
	insert = "Insert",
	lt = "<",
	bar = "|",
	bslash = "\\",
	leftmouse = "left click",
	["2-leftmouse"] = "double click",
	rightmouse = "right click",
	middlemouse = "middle click",
	scrollwheelup = "scroll wheel up",
	scrollwheeldown = "scroll wheel down",
	scrollwheelleft = "scroll wheel left",
	scrollwheelright = "scroll wheel right",
	nop = "Nop (does nothing)",
	kplus = "keypad +",
	kminus = "keypad -",
	kmultiply = "keypad *",
	kdivide = "keypad /",
	kenter = "keypad Enter",
	kpoint = "keypad .",
}

local MODIFIERS = { c = "Ctrl", a = "Alt", m = "Alt", s = "Shift", d = "Cmd" }

--- Spell one <...> token, without the angle brackets. A name that is not known stays as one token.
---@param inner string
---@return string?
local function spell_token(inner)
	local rest, parts = inner, {}
	while true do
		local mod, remainder = rest:match("^(%a)%-(.+)$")
		if not (mod and MODIFIERS[mod:lower()]) then
			break
		end
		parts[#parts + 1] = MODIFIERS[mod:lower()]
		rest = remainder
	end
	local lower = rest:lower()
	local name = NAMED[lower]
	if not name then
		if #rest == 1 and #parts > 0 then
			name = lower
			-- <A-J> is Alt+Shift+j. <C-J> is the same key as <C-j>, so Ctrl keeps no Shift.
			if rest:match("%u") and not vim.tbl_contains(parts, "Shift") and not vim.tbl_contains(parts, "Ctrl") then
				parts[#parts + 1] = "Shift"
			end
		elseif lower:match("^f%d+$") then
			name = rest:upper()
		elseif lower:match("^k%d$") then
			name = "keypad " .. lower:sub(2)
		elseif #parts > 0 then
			name = rest
		elseif rest:match("^[%w_]+$") then
			return "<" .. rest .. ">"
		else
			return nil
		end
	end
	parts[#parts + 1] = name
	return table.concat(parts, "+")
end

---@param keys string a single key sequence, not a list of alternatives
---@return string
local function spell_one(keys)
	if keys:sub(1, 1) == ":" then
		local command = keys:gsub("<[cC][rR]>$", "")
		return "type " .. command .. " then Enter"
	end
	local parts = {}
	local i = 1
	while i <= #keys do
		local char = keys:sub(i, i)
		local token = char == "<" and keys:match("^<([^<>%s]+)>", i) or nil
		local spoken = token and spell_token(token)
		if spoken then
			parts[#parts + 1] = spoken
			i = i + #token + 2
		else
			if char == " " then
				parts[#parts + 1] = "Space"
			elseif char:match("%u") then
				parts[#parts + 1] = "Shift+" .. char:lower()
			else
				parts[#parts + 1] = char
			end
			i = i + 1
		end
	end
	return table.concat(parts, ", then ")
end

--- Spell a key sequence. Alternatives are separated by " / " and joined with " or ".
---@param keys string?
---@return string
function M.spell(keys)
	if not keys or keys == "" then
		return ""
	end
	local spelled = {}
	for _, alternative in ipairs(vim.split(keys, " / ", { plain = true })) do
		spelled[#spelled + 1] = spell_one(alternative)
	end
	return table.concat(spelled, " or ")
end

--- Replace <leader> and <localleader> with the real keys.
---@param keys string
---@return string
function M.expand_leaders(keys)
	local leader = vim.g.mapleader or "\\"
	local localleader = vim.g.maplocalleader or "\\"
	keys = keys:gsub("<[Ll][Oo][Cc][Aa][Ll][Ll][Ee][Aa][Dd][Ee][Rr]>", function()
		return localleader
	end)
	keys = keys:gsub("<[Ll][Ee][Aa][Dd][Ee][Rr]>", function()
		return leader
	end)
	return keys
end

--- One spelling per key, so "<leader>ff" and " ff" compare equal.
---@param keys string
---@return string
function M.canon(keys)
	return vim.fn.keytrans(vim.keycode(M.expand_leaders(keys)))
end

--- The alternatives of a key list.
---@param keys string
---@return string[]
function M.alternatives(keys)
	return vim.split(keys, " / ", { plain = true })
end

return M
