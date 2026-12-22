-- howto: a cheatsheet (home view) and a searchable "how do I ..." guide for LazyVim.
-- <leader>h opens the home view. Press / in it to search. Entries live in entries.lua and terms.lua.
local cheatsheet = require("howto.cheatsheet")
local spell = require("howto.spell")

local M = {}

M.spell = spell.spell

local MODE_NAMES = {
	n = "Normal",
	x = "Visual",
	v = "Visual",
	s = "Select",
	i = "Insert",
	o = "Operator-pending",
	c = "Command-line",
	t = "Terminal",
}

local SOURCE_NAMES = {
	entry = "hand-written entry",
	term = "glossary",
	keymap = "keymap (read from your running Neovim)",
}

local WRAP_WIDTH = 66

---@type snacks.win?
local home_win

--- Hand-written entries, then the glossary.
---@return table[]
function M.entries()
	return require("howto.entries").list()
end

---@return table[]
function M.terms()
	return require("howto.terms").list()
end

---@return table[]
function M.static_entries()
	local all = vim.list_extend({}, M.entries())
	return vim.list_extend(all, M.terms())
end

---@param text string
---@param width number
---@return string[]
local function wrap(text, width)
	local lines, line = {}, ""
	for word in text:gmatch("%S+") do
		if line ~= "" and #line + #word + 1 > width then
			lines[#lines + 1] = line
			line = word
		else
			line = line == "" and word or (line .. " " .. word)
		end
	end
	if line ~= "" then
		lines[#lines + 1] = line
	end
	return lines
end

---@param letters string
---@return string
local function mode_names(letters)
	local names, seen = {}, {}
	for letter in letters:gmatch(".") do
		local name = MODE_NAMES[letter]
		if name and not seen[name] then
			seen[name] = true
			names[#names + 1] = name
		end
	end
	return table.concat(names, ", ")
end

---@param text string
---@return string
local function code(text)
	return text:find("`", 1, true) and ("`` " .. text .. " ``") or ("`" .. text .. "`")
end

--- The keys that Enter feeds for an entry, or nil when Enter only shows the explanation.
---@param entry table
---@return string?
function M.runnable(entry)
	if entry.run == false or not (entry.mode or ""):find("n", 1, true) then
		return nil
	end
	if entry.source == "keymap" then
		return entry.raw
	end
	local keys = entry.keys
	if not keys or keys == "" or keys:find(" / ", 1, true) or keys:sub(1, 1) == ":" then
		return nil
	end
	if vim.fn.maparg(spell.expand_leaders(keys), "n") == "" then
		return nil
	end
	return keys
end

---@param entry table
---@return string
local function preview_markdown(entry)
	local lines = { "# " .. entry.title, "" }
	if entry.section then
		lines[#lines + 1] = "- **Section:** " .. entry.section
	end
	if entry.mode and entry.mode ~= "" then
		lines[#lines + 1] = "- **Mode:** " .. mode_names(entry.mode)
	end
	if entry.keys and entry.keys ~= "" then
		lines[#lines + 1] = "- **Keys:** " .. code(entry.keys)
		lines[#lines + 1] = "- **Say it:** " .. cheatsheet.spoken(entry)
	end
	lines[#lines + 1] = "- **Source:** " .. SOURCE_NAMES[entry.source]
	lines[#lines + 1] = ""
	vim.list_extend(lines, wrap(entry.explanation, WRAP_WIDTH))
	if entry.aliases and #entry.aliases > 0 then
		lines[#lines + 1] = ""
		vim.list_extend(lines, wrap("Also found by: " .. table.concat(entry.aliases, ", "), WRAP_WIDTH))
	end
	lines[#lines + 1] = ""
	if M.runnable(entry) then
		lines[#lines + 1] = "Press Enter to close the search and run these keys."
	else
		lines[#lines + 1] = "Enter does nothing here: this entry is an explanation."
	end
	return table.concat(lines, "\n")
end

---@param entry table
---@return table
local function picker_item(entry)
	return {
		text = table.concat({
			entry.title,
			table.concat(entry.aliases or {}, " "),
			entry.keys or "",
			entry.label or "",
			entry.section or "",
			cheatsheet.spoken(entry),
		}, " "),
		title = entry.title,
		entry = entry,
		preview = { text = preview_markdown(entry), ft = "markdown", loc = false },
	}
end

--- Every searchable item: the way back home, hand-written entries, the glossary and live keymaps.
---@return table[]
function M.items()
	local static = M.static_entries()
	local covered = {}
	for _, entry in ipairs(static) do
		if entry.mode and entry.keys and entry.keys ~= "" and entry.keys:sub(1, 1) ~= ":" then
			for _, alternative in ipairs(spell.alternatives(entry.keys)) do
				for mode in entry.mode:gmatch(".") do
					covered[mode .. ":" .. spell.canon(alternative)] = true
				end
			end
		end
	end

	local items = {
		{
			text = "Cheatsheet (home) back start",
			title = "Cheatsheet (home)",
			go_home = true,
			preview = {
				text = "# Cheatsheet (home)\n\nPress Enter to go back to the cheatsheet.\nCtrl+h in the search does the same.",
				ft = "markdown",
				loc = false,
			},
		},
	}
	for _, entry in ipairs(static) do
		items[#items + 1] = picker_item(entry)
	end
	for _, live in ipairs(require("howto.live").items(covered)) do
		items[#items + 1] = picker_item({
			section = "Live keymaps",
			title = live.title,
			keys = live.keys,
			raw = live.raw,
			mode = live.mode,
			aliases = {},
			kind = "vim",
			source = "keymap",
			explanation = "This key is mapped in your running Neovim, by LazyVim or a plugin. Its description is: "
				.. live.title
				.. ". To see which file set it, type :verbose map "
				.. live.keys
				.. " in Normal mode.",
		})
	end
	return items
end

---@param text string
---@param width number
---@return string
local function pad(text, width)
	return text .. string.rep(" ", math.max(width - vim.fn.strdisplaywidth(text), 1))
end

---@param item table
---@return table[]
local function format(item)
	if item.go_home then
		return { { "Cheatsheet (home)", "Title" }, { "   back to the cheatsheet", "Comment" } }
	end
	local entry = item.entry
	return {
		{ pad(entry.title, 48) },
		{ pad(entry.label or entry.keys or "", 24), "Special" },
		{ cheatsheet.spoken(entry), "Comment" },
	}
end

---@param picker snacks.Picker
---@param item table?
local function confirm(picker, item)
	if not item then
		return
	end
	if item.go_home then
		picker:norm(function()
			picker:close()
			vim.schedule(M.home)
		end)
		return
	end
	local keys = M.runnable(item.entry)
	if not keys then
		return
	end
	picker:norm(function()
		picker:close()
		local feed = vim.keycode(spell.expand_leaders(keys))
		vim.api.nvim_feedkeys(feed, "mt", false)
	end)
end

--- Open the search picker.
function M.search()
	Snacks.picker.pick({
		title = "How do I...?  Type to search.  Ctrl+h: cheatsheet",
		items = M.items(),
		format = format,
		preview = "preview",
		confirm = confirm,
		actions = {
			howto_home = function(picker)
				picker:norm(function()
					picker:close()
					vim.schedule(M.home)
				end)
			end,
		},
		win = {
			input = { keys = { ["<c-h>"] = { "howto_home", mode = { "i", "n" } } } },
			list = { keys = { ["<c-h>"] = "howto_home" } },
		},
	})
end

--- Close the home view when it is open.
function M.close()
	if home_win and home_win:valid() then
		home_win:close()
	end
	home_win = nil
end

--- The window of the home view, or nil when it is closed.
---@return snacks.win?
function M.home_win()
	return home_win and home_win:valid() and home_win or nil
end

--- Open the home view: the cheatsheet of day-to-day keys.
function M.home()
	M.close()
	home_win = Snacks.win({
		text = cheatsheet.lines(M.static_entries()),
		ft = "markdown",
		enter = true,
		width = 0.9,
		height = 0.9,
		border = "rounded",
		title = " How do I...? ",
		title_pos = "center",
		footer = " / search   q close ",
		footer_pos = "center",
		wo = { wrap = false, cursorline = true, conceallevel = 0 },
		bo = { filetype = "markdown" },
		keys = {
			q = "close",
			["<Esc>"] = "close",
			["/"] = function(self)
				self:close()
				vim.schedule(M.search)
			end,
		},
	})
	vim.bo[home_win.buf].modifiable = false
end

return M
