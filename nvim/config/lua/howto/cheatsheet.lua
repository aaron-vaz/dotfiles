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

local MAX_KEYS, MAX_SAY = 24, 28
local MIN_ACTION = 24
local DEFAULT_WIDTH = 86

---@param entry table
---@return string
function M.spoken(entry)
	return entry.say or spell.spell(entry.keys)
end

--- The say-it text of the home view: a command typed on the command line (keys start with ":") with
--- no explicit "say" reads short, because the full spelling is long. The search keeps M.spoken.
---@param entry table
---@return string
function M.home_spoken(entry)
	if not entry.say and entry.keys:sub(1, 1) == ":" then
		return "type it, then Enter"
	end
	return M.spoken(entry)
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

--- Split a text into lines of at most "width" columns, at spaces. A word that is too long is cut.
---@param text string
---@param width number
---@return string[]
local function wrap(text, width)
	local lines, line = {}, ""
	local function flush()
		if line ~= "" then
			lines[#lines + 1] = line
			line = ""
		end
	end
	for word in text:gmatch("%S+") do
		while vim.fn.strdisplaywidth(word) > width do
			flush()
			local head = vim.fn.strcharpart(word, 0, width)
			lines[#lines + 1] = head
			word = vim.fn.strcharpart(word, vim.fn.strchars(head))
		end
		if line ~= "" and vim.fn.strdisplaywidth(line) + 1 + vim.fn.strdisplaywidth(word) > width then
			flush()
		end
		line = line == "" and word or (line .. " " .. word)
	end
	flush()
	return #lines > 0 and lines or { "" }
end

---@param text string
---@param width number
---@return string
local function pad(text, width)
	return text .. string.rep(" ", math.max(width - vim.fn.strdisplaywidth(text), 0))
end

--- The lines of the home view. No line is wider than "width": the key, the spoken keys and the
--- action each wrap inside their own column.
--- Also returns the first and last line of every entry ({ entry, first, last }) and the column
--- widths ({ keys, say, action }), so a test can read the rows column by column.
---@param entries table[] hand-written entries and terms
---@param width? number the columns of text that fit in the window
---@return string[] lines
---@return table[] spans
---@return table columns
function M.render(entries, width)
	width = width or DEFAULT_WIDTH
	local by_section = {}
	local key_width, say_width = 0, 0
	for _, entry in ipairs(entries) do
		if entry.home then
			by_section[entry.section] = by_section[entry.section] or {}
			table.insert(by_section[entry.section], entry)
			key_width = math.max(key_width, math.min(vim.fn.strdisplaywidth(keys_column(entry)), MAX_KEYS))
			say_width = math.max(say_width, math.min(vim.fn.strdisplaywidth(M.home_spoken(entry)), MAX_SAY))
		end
	end
	key_width = math.min(key_width, math.max(width - 6 - MIN_ACTION - 12, 8))
	local action_width = width - 6 - key_width - say_width
	if action_width < MIN_ACTION then
		say_width = math.max(say_width - (MIN_ACTION - action_width), 12)
		action_width = math.max(width - 6 - key_width - say_width, 12)
	end

	local spans = {}
	local lines = { "/ search   q close", "", "# How do I...?  LazyVim cheatsheet", "" }
	vim.list_extend(lines, wrap("Columns: key | say it | what it does. Space is the leader key. Press Space and wait to see the menu.", width))
	vim.list_extend(lines, wrap("j / k scroll, Ctrl-d / Ctrl-u page down and up. Press / to search every key and term by words.", width))
	for _, section in ipairs(SECTIONS) do
		local rows = by_section[section]
		if rows then
			vim.list_extend(lines, { "", "## " .. section, "" })
			for _, entry in ipairs(rows) do
				local keys = wrap(keys_column(entry), key_width)
				local say = wrap(M.home_spoken(entry), say_width)
				local action = wrap(entry.home, action_width)
				spans[#spans + 1] = { entry = entry, first = #lines + 1, last = #lines + math.max(#keys, #say, #action) }
				for row = 1, math.max(#keys, #say, #action) do
					local line = table.concat({
						"  ",
						pad(keys[row] or "", key_width),
						"  ",
						pad(say[row] or "", say_width),
						"  ",
						action[row] or "",
					})
					lines[#lines + 1] = (line:gsub("%s+$", ""))
				end
			end
		end
	end
	return lines, spans, { keys = key_width, say = say_width, action = action_width }
end

---@param entries table[] hand-written entries and terms
---@param width? number the columns of text that fit in the window
---@return string[]
function M.lines(entries, width)
	return (M.render(entries, width))
end

return M
