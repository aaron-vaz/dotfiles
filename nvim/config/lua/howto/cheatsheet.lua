-- Builds the home view: the entries that have a "home" text, grouped by section.
local spell = require("howto.spell")

local M = {}

local SECTIONS = {
	"Terms",
	"File tree",
	"Find and open",
	"Buffers and windows",
	"Code and LSP",
	"Editing",
	"Git",
	"Toggles",
	"Get help",
}

local MAX_KEYS, MAX_SAY = 26, 38

---@param entry table
---@return string
function M.spoken(entry)
	return entry.say or spell.spell(entry.keys)
end

---@param entry table
---@return string
local function keys_column(entry)
	if entry.label then
		return entry.label
	end
	return entry.keys
end

--- The sections of the home view, in order.
---@return string[]
function M.sections()
	return SECTIONS
end

---@param entries table[] hand-written entries and terms
---@return string[]
function M.lines(entries)
	local by_section = {}
	local key_width, say_width = 0, 0
	for _, entry in ipairs(entries) do
		if entry.home then
			by_section[entry.section] = by_section[entry.section] or {}
			table.insert(by_section[entry.section], entry)
			key_width = math.max(key_width, math.min(vim.fn.strdisplaywidth(keys_column(entry)), MAX_KEYS))
			say_width = math.max(say_width, math.min(vim.fn.strdisplaywidth(M.spoken(entry)), MAX_SAY))
		end
	end

	local function pad(text, width)
		return text .. string.rep(" ", math.max(width - vim.fn.strdisplaywidth(text), 0))
	end

	local lines = {
		"/ search   q close",
		"",
		"# How do I...?  LazyVim cheatsheet",
		"",
		"Columns: key | say it | what it does.  Space is the leader key. Press Space and wait to see the menu.",
		"j / k scroll, Ctrl-d / Ctrl-u page down and up. Press / to search every key and term by words.",
	}
	for _, section in ipairs(SECTIONS) do
		local rows = by_section[section]
		if rows then
			vim.list_extend(lines, { "", "## " .. section, "" })
			for _, entry in ipairs(rows) do
				lines[#lines + 1] = table.concat({
					"  ",
					pad(keys_column(entry), key_width),
					"  ",
					pad(M.spoken(entry), say_width),
					"  ",
					entry.home,
				})
			end
		end
	end
	return lines
end

return M
