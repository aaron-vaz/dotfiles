#!/bin/bash
# Headless test of the howto plugin (nvim/config/lua/howto) against the real, linked Neovim config.
# Run it after any change to nvim/config/lua/howto/ or nvim/config/lua/plugins/howto.lua:
#   bash nvim/test-howto.sh
# Exits non-zero when a check fails. The first run may be slow while plugins load.
# Neovim runs with -i NONE (no ShaDa file is read or written) and under timeout, so a Lua syntax error
# cannot hang it.

set -u

here=$(cd "$(dirname "$0")" && pwd)

if ! command -v nvim > /dev/null 2>&1
then
  echo "nvim is not installed" >&2
  exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cat > "$work/test.lua" << 'LUA'
io.stdout:setvbuf("no")
local passed, failed = 0, 0

local function check(name, ok, detail)
  if ok then
    passed = passed + 1
    return
  end
  failed = failed + 1
  io.stdout:write("FAIL " .. name .. (detail and (": " .. tostring(detail)) or "") .. "\n")
end

local watchdog

local function finish()
  if watchdog then
    watchdog:stop()
  end
  io.stdout:write(("howto test: %d passed, %d failed\n"):format(passed, failed))
  vim.cmd(failed == 0 and "qa!" or "cquit 1")
end

local function run()
  -- The linked config must be the one in this repo.
  local config = vim.uv.fs_realpath(vim.fn.stdpath("config"))
  local expected = vim.uv.fs_realpath(vim.env.HOWTO_CONFIG)
  check("config is the repo config", config == expected, tostring(config) .. " vs " .. tostring(expected))
  if config ~= expected then
    return
  end

  -- LazyVim loads its keymaps on VeryLazy: wait for one of them.
  local ready = vim.wait(15000, function()
    return vim.fn.maparg("<leader>qq", "n") ~= "" and vim.fn.maparg("<leader>e", "n") ~= ""
  end, 50)
  check("LazyVim keymaps are loaded", ready)
  if not ready then
    return
  end
  vim.v.errmsg = ""

  local ok, howto = pcall(require, "howto")
  check("require howto", ok, howto)
  if not ok then
    return
  end
  local spell = require("howto.spell")

  -- 1. Spell-out
  local spell_cases = {
    { "<leader>ff", "Space, then f, then f" },
    { "<C-s>", "Ctrl+s" },
    { "<c-s>", "Ctrl+s" },
    { "<A-j>", "Alt+j" },
    { "<A-J>", "Alt+Shift+j" },
    { "<C-J>", "Ctrl+j" },
    { "<ScrollWheelUp>", "scroll wheel up" },
    { "<Nop>", "Nop (does nothing)" },
    { "<k0>", "keypad 0" },
    { "<Foo>", "<Foo>" },
    { "x<Foo>y", "x, then <Foo>, then y" },
    { "<M-j>", "Alt+j" },
    { "<S-h>", "Shift+h" },
    { "H", "Shift+h" },
    { "<CR>", "Enter" },
    { "<cr>", "Enter" },
    { "<BS>", "Backspace" },
    { "<Esc>", "Escape" },
    { "<Tab>", "Tab" },
    { "<localleader>r", "\\ (backslash), then r" },
    { "<c-/>", "Ctrl+/" },
    { "ciw", "c, then i, then w" },
    { ":w", "type :w then Enter" },
    { ":w<CR>", "type :w then Enter" },
    { " ", "Space" },
    { " ff", "Space, then f, then f" },
    { "<leader><space>", "Space, then Space" },
    { "<leader>", "Space" },
    { "<lt>", "<" },
    { "<C-S-i>", "Ctrl+Shift+i" },
    { "<S-CR>", "Shift+Enter" },
    { "]d / [d", "], then d or [, then d" },
    { "<leader>/", "Space, then /" },
    { ">", ">" },
    { "<", "<" },
    { "gcc", "g, then c, then c" },
  }
  for _, case in ipairs(spell_cases) do
    local got = howto.spell(case[1])
    check("spell " .. vim.inspect(case[1]), got == case[2], vim.inspect(got) .. " ~= " .. vim.inspect(case[2]))
  end

  -- 2. Entries
  local entries = howto.entries()
  local terms = howto.terms()
  check("at least 140 hand-written entries", #entries >= 140, #entries)
  check("glossary has at least 15 terms", #terms >= 15, #terms)
  local kinds = { map = true, lsp = true, git = true, tree = true, vim = true }
  for _, entry in ipairs(entries) do
    local label = "entry " .. tostring(entry.title)
    check(label .. " has title, keys, explanation", (entry.title or "") ~= "" and (entry.keys or "") ~= "" and (entry.explanation or "") ~= "")
    check(label .. " has a valid kind", kinds[entry.kind] == true, entry.kind)
    check(label .. " has a section", (entry.section or "") ~= "")
  end
  for _, term in ipairs(terms) do
    check("term " .. tostring(term.title) .. " has title and explanation", (term.title or "") ~= "" and (term.explanation or "") ~= "")
  end

  -- 3. Keys of the entries exist
  local lazy_dir = vim.fn.stdpath("data") .. "/lazy"
  local sources = {
    lsp = { "LazyVim/lua/lazyvim/plugins/lsp/init.lua", "LazyVim/lua/lazyvim/plugins/extras/editor/snacks_picker.lua" },
    git = { "LazyVim/lua/lazyvim/plugins/editor.lua" },
    tree = { "neo-tree.nvim/lua/neo-tree/defaults.lua", "LazyVim/lua/lazyvim/plugins/extras/editor/neo-tree.lua" },
  }
  local source_text = {}
  for kind, files in pairs(sources) do
    local parts = {}
    for _, file in ipairs(files) do
      local lines = vim.fn.readfile(lazy_dir .. "/" .. file)
      check("plugin source " .. file .. " exists", #lines > 0)
      parts[#parts + 1] = table.concat(lines, "\n")
    end
    source_text[kind] = table.concat(parts, "\n")
  end

  -- Neo-tree: key -> the command the entry describes, as written in the neo-tree defaults or the
  -- LazyVim extra. The key shown in the entry (a list of alternatives) is the table key.
  local tree_commands = {
    a = { a = "add" },
    A = { A = "add_directory" },
    r = { r = "rename" },
    b = { b = "rename_basename" },
    d = { d = "delete" },
    T = { T = "trash" },
    y = { y = "copy_to_clipboard" },
    x = { x = "cut_to_clipboard" },
    p = { p = "paste_from_clipboard" },
    ["<C-r>"] = { ["<C-r>"] = "clear_clipboard" },
    c = { c = "copy" },
    m = { m = "move" },
    ["<CR> / l"] = { ["<CR>"] = "open", l = "open" },
    h = { h = "close_node" },
    s = { s = "open_vsplit" },
    S = { S = "open_split" },
    t = { t = "open_tabnew" },
    w = { w = "open_with_window_picker" },
    P = { P = "toggle_preview" },
    H = { H = "toggle_hidden" },
    ["/"] = { ["/"] = "fuzzy_finder" },
    ["."] = { ["."] = "set_root" },
    ["<BS>"] = { ["<BS>"] = "navigate_up" },
    ["]g / [g"] = { ["]g"] = "next_git_modified", ["[g"] = "prev_git_modified" },
    z = { z = "close_all_nodes" },
    R = { R = "refresh" },
    ["< / >"] = { ["<"] = "prev_source", [">"] = "next_source" },
    q = { q = "close_window" },
    ["?"] = { ["?"] = "show_help" },
  }
  for _, entry in ipairs(entries) do
    if entry.kind == "tree" then
      -- Y and O are functions in the LazyVim extra: they are checked by their desc below.
      check("tree entry " .. entry.title .. " has an expected command", tree_commands[entry.keys] ~= nil or entry.keys == "Y" or entry.keys == "O", entry.keys)
    end
  end
  local tree_text = source_text.tree
  check("tree Y copies the path", tree_text:find('["Y"] = {', 1, true) ~= nil and tree_text:find("Copy Path to Clipboard", 1, true) ~= nil)
  check("tree O opens with the system app", tree_text:find('["O"] = {', 1, true) ~= nil and tree_text:find("Open with System Application", 1, true) ~= nil)
  check("tree P is not a float", tree_text:find('["P"] = { "toggle_preview", config = { use_float = false } }', 1, true) ~= nil)

  -- ":" entries must name a command that exists in this Neovim.
  for _, entry in ipairs(entries) do
    if entry.keys:sub(1, 1) == ":" and entry.keys ~= ":" then
      local command = entry.keys:match("^:%%?(%a+)") or entry.keys:match("^:(!)")
      check("command entry " .. entry.keys .. " has a command name", command ~= nil)
      if command then
        check("command :" .. command .. " exists for " .. entry.title, vim.fn.exists(":" .. command) > 0, command)
      end
    end
  end

  for _, entry in ipairs(entries) do
    local skip = entry.needs and vim.fn.executable(entry.needs) == 0
    if not skip and entry.kind == "map" then
      for _, alternative in ipairs(spell.alternatives(entry.keys)) do
        for mode in entry.mode:gmatch(".") do
          local map = vim.fn.maparg(spell.expand_leaders(alternative), mode, false, true)
          check("map " .. alternative .. " (" .. mode .. ") resolves for " .. entry.title, next(map) ~= nil)
        end
      end
    elseif not skip and entry.kind == "tree" and tree_commands[entry.keys] then
      for alternative, command in pairs(tree_commands[entry.keys]) do
        -- <C-r> and <c-r> are the same key; a and A are not.
        local text = source_text.tree
        if alternative:sub(1, 1) == "<" and #alternative > 1 then
          text, alternative = text:lower(), alternative:lower()
        end
        local key = vim.pesc('["' .. alternative .. '"] = ')
        local found = text:find(key .. '"' .. command .. '"') ~= nil or text:find(key .. '{%s*"' .. command .. '"') ~= nil
        check("tree key " .. alternative .. " runs " .. command .. " for " .. entry.title, found)
      end
    elseif not skip and source_text[entry.kind] then
      for _, alternative in ipairs(spell.alternatives(entry.keys)) do
        local text, needle = source_text[entry.kind], '"' .. alternative .. '"'
        if alternative:find("<", 1, true) and #alternative > 1 then
          text, needle = text:lower(), needle:lower()
        end
        check(
          entry.kind .. " key " .. alternative .. " is in the plugin source for " .. entry.title,
          text:find(needle, 1, true) ~= nil
        )
      end
    end
  end

  -- 4. Cheatsheet content
  local cheatsheet = require("howto.cheatsheet")
  local lines = cheatsheet.lines(howto.static_entries())
  check("cheatsheet header", lines[1] == "/ search   q close", lines[1])
  check("cheatsheet has more than 80 lines", #lines > 80, #lines)
  local text = table.concat(lines, "\n")
  for _, section in ipairs(cheatsheet.sections()) do
    check("cheatsheet has section " .. section, text:find("## " .. section, 1, true) ~= nil)
  end
  -- Wide enough that no action text wraps.
  local wide_text = table.concat(cheatsheet.lines(howto.static_entries(), 400), "\n")
  for _, width in ipairs({ 60, 86, 100, 140 }) do
    local widest = 0
    for _, line in ipairs(cheatsheet.lines(howto.static_entries(), width)) do
      widest = math.max(widest, vim.fn.strdisplaywidth(line))
    end
    check("cheatsheet lines fit " .. width .. " columns", widest <= width, widest)
  end
  -- Every column of an entry rebuilds its full text from the rows, read column by column.
  local function squash(s)
    return (s:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
  end
  for _, width in ipairs({ 80, 100, 140, 150 }) do
    local rendered, spans, columns = cheatsheet.render(howto.static_entries(), width)
    check("cheatsheet has a span per home entry at " .. width, #spans > 0, #spans)
    for _, span in ipairs(spans) do
      local keys, say, action = {}, {}, {}
      for index = span.first, span.last do
        local row = rendered[index]
        local say_start = 2 + columns.keys + 2
        local action_start = say_start + columns.say + 2
        local keys_cell = vim.fn.strcharpart(row, 2, columns.keys)
        local say_cell = vim.fn.strcharpart(row, say_start, columns.say)
        local action_cell = vim.fn.strcharpart(row, action_start)
        check("cheatsheet column gaps are blank at " .. width .. " for " .. span.entry.title,
          vim.fn.strcharpart(row, 0, 2) == "  "
            and vim.trim(vim.fn.strcharpart(row, 2 + columns.keys, 2)) == ""
            and vim.trim(vim.fn.strcharpart(row, say_start + columns.say, 2)) == "",
          row)
        keys[#keys + 1], say[#say + 1], action[#action + 1] = keys_cell, say_cell, action_cell
      end
      local label = " at " .. width .. " for " .. span.entry.title
      local expected_keys = span.entry.label or span.entry.keys
      check("cheatsheet keys column rebuilds" .. label, squash(table.concat(keys, " ")) == squash(expected_keys),
        table.concat(keys, "|"))
      check("cheatsheet say-it column rebuilds" .. label,
        squash(table.concat(say, " ")) == squash(cheatsheet.home_spoken(span.entry)), table.concat(say, "|"))
      local entry = span.entry
      check("cheatsheet action column rebuilds" .. label,
        squash(table.concat(action, " ")) == squash(entry.home), table.concat(action, "|"))
    end
  end
  for _, entry in ipairs(howto.static_entries()) do
    if entry.title == "What is Command mode?" then
      check("Command mode home say text", cheatsheet.home_spoken(entry) == "type :, then the command, then Enter", cheatsheet.home_spoken(entry))
    end
  end
  -- A command typed on the command line reads short in the home view; the search keeps the full text.
  local command_rows = 0
  for _, entry in ipairs(howto.static_entries()) do
    if entry.home and entry.keys:sub(1, 1) == ":" then
      command_rows = command_rows + 1
      local expected = entry.say or "type it, then Enter"
      check("home say-it for " .. entry.keys, cheatsheet.home_spoken(entry) == expected, cheatsheet.home_spoken(entry))
      local rendered, spans, columns = cheatsheet.render(howto.static_entries(), 150)
      for _, span in ipairs(spans) do
        -- An explicit say text may be wider than the say column and wrap.
        if span.entry == entry and not entry.say then
          local row = vim.fn.strcharpart(rendered[span.first], 4 + columns.keys, columns.say)
          check("home say column for " .. entry.keys .. " reads " .. expected, vim.trim(row) == expected, row)
          check("home row for " .. entry.keys .. " is one line at 150", span.first == span.last, span.last - span.first + 1)
        end
      end
      check("search keeps the full spelling for " .. entry.keys, cheatsheet.spoken(entry) == (entry.say or spell.spell(entry.keys)))
    end
  end
  check("home has command rows", command_rows > 0, command_rows)
  check("spell keeps the full text for a command", spell.spell(":w") == "type :w then Enter")
  for _, entry in ipairs(howto.static_entries()) do
    if entry.home then
      check("cheatsheet shows " .. entry.title, wide_text:find(entry.home, 1, true) ~= nil)
    end
  end

  -- 5. Items and live keymaps
  local items = howto.items()
  check("search has more than 150 items", #items > 150, #items)
  check("first search item is the way home", items[1] and items[1].go_home == true)
  local live_count, clash = 0, nil
  local hand = {}
  for _, entry in ipairs(howto.static_entries()) do
    for _, alternative in ipairs(spell.alternatives(entry.keys)) do
      for mode in (entry.mode or ""):gmatch(".") do
        hand[mode .. ":" .. spell.canon(alternative)] = true
      end
    end
  end
  for _, item in ipairs(items) do
    if item.entry and item.entry.source == "keymap" then
      live_count = live_count + 1
      for mode in item.entry.mode:gmatch(".") do
        if hand[mode .. ":" .. spell.canon(item.entry.raw)] then
          clash = item.entry.keys
        end
      end
      check("live keymap has a title", (item.entry.title or "") ~= "")
    end
  end
  check("live keymaps are listed", live_count > 20, live_count)
  check("hand-written entries win over live keymaps", clash == nil, clash)
  -- <leader>ff has a described LazyVim map and a hand-written entry: only the entry may be listed.
  local ff = vim.fn.maparg(spell.expand_leaders("<leader>ff"), "n", false, true)
  check("<leader>ff has a described live map", (ff.desc or "") ~= "", ff.desc)
  local ff_items = 0
  for _, item in ipairs(items) do
    if item.entry and item.entry.keys == "<leader>ff" then
      ff_items = ff_items + 1
      check("<leader>ff is the hand-written entry", item.entry.source == "entry", item.entry.source)
    end
  end
  check("<leader>ff is listed once", ff_items == 1, ff_items)

  -- The preview and Enter agree: "Press Enter" shows exactly when Enter has keys to run.
  for _, item in ipairs(items) do
    if item.entry then
      local says_enter = item.preview.text:find("Press Enter to close the search and run these keys.", 1, true) ~= nil
      check("preview matches Enter for " .. item.title, says_enter == (item.run ~= nil), tostring(item.run))
    end
  end

  -- 6. Home view opens and closes
  local home_ok, home_err = pcall(howto.home)
  check("home opens", home_ok, home_err)
  local win = howto.home_win()
  check("home window is valid", win ~= nil)
  if win then
    check("home is markdown", vim.bo[win.buf].filetype == "markdown", vim.bo[win.buf].filetype)
    check("home is floating", vim.api.nvim_win_get_config(win.win).relative ~= "")
    check("home is focused", vim.api.nvim_get_current_win() == win.win)
    check("home header line", vim.api.nvim_buf_get_lines(win.buf, 0, 1, false)[1] == "/ search   q close")
    vim.api.nvim_feedkeys("q", "mx", false)
    check("q closes home", howto.home_win() == nil)
  end

  -- The home view fits the window at several editor widths, 100 columns among them.
  local columns = vim.o.columns
  for _, width in ipairs({ 80, 100, 140 }) do
    vim.o.columns = width
    check("editor is " .. width .. " columns wide", vim.o.columns == width, vim.o.columns)
    howto.home()
    local narrow = howto.home_win()
    check("home opens at " .. width .. " columns", narrow ~= nil)
    if narrow then
      local window_width = vim.api.nvim_win_get_width(narrow.win)
      local widest = 0
      for _, line in ipairs(vim.api.nvim_buf_get_lines(narrow.buf, 0, -1, false)) do
        widest = math.max(widest, vim.fn.strdisplaywidth(line))
      end
      check("home fits at " .. width .. " columns", widest <= window_width, widest .. " > " .. window_width)
      howto.close()
    end
  end
  vim.o.columns = columns

  -- 7. The picker opens with more than 150 items and closes
  local search_ok, search_err = pcall(howto.search)
  check("search opens", search_ok, search_err)
  local picker
  vim.wait(5000, function()
    picker = Snacks.picker.current or (Snacks.picker.get() or {})[1]
    return picker ~= nil and picker:count() > 150
  end, 50)
  check("picker is open", picker ~= nil)
  if picker then
    check("picker has more than 150 items", picker:count() > 150, picker:count())
    -- The way home is Alt+c in the input (Insert and Normal) and in the list. Ctrl+h stays Backspace.
    for _, mode in ipairs({ "i", "n" }) do
      local map = vim.api.nvim_buf_call(picker.input.win.buf, function()
        return vim.fn.maparg("<a-c>", mode, false, true)
      end)
      check("Alt+c is mapped in the input (" .. mode .. ")", next(map) ~= nil)
    end
    local list_map = vim.api.nvim_buf_call(picker.list.win.buf, function()
      return vim.fn.maparg("<a-c>", "n", false, true)
    end)
    check("Alt+c is mapped in the list", next(list_map) ~= nil)
    local backspace = vim.api.nvim_buf_call(picker.input.win.buf, function()
      return vim.fn.maparg("<c-h>", "i")
    end)
    check("Ctrl+h is not mapped in the input (Insert)", backspace == "", backspace)
    picker:close()
    local closed = vim.wait(2000, function()
      return #(Snacks.picker.get() or {}) == 0
    end, 50)
    check("picker closes", closed)
  end

  -- 8. Enter runs the keys of an entry that maps to a Normal-mode map, and ignores the others
  local function find_item(title)
    for _, item in ipairs(howto.items()) do
      if item.title == title then
        return item
      end
    end
  end
  check("tree key entry is not runnable", howto.runnable(find_item("Create a file in the tree").entry) == nil)
  check("term entry is not runnable", howto.runnable(find_item("What is leader?").entry) == nil)
  check("map entry is runnable", howto.runnable(find_item("Toggle line wrap").entry) == "<leader>uw")
  local wrap_before = vim.wo.wrap
  howto.search()
  local confirming
  vim.wait(3000, function()
    confirming = (Snacks.picker.get() or {})[1]
    return confirming ~= nil and confirming:count() > 150
  end, 50)
  check("picker for Enter test is open", confirming ~= nil)
  if confirming then
    confirming.opts.confirm(confirming, find_item("Toggle line wrap"))
    check("Enter closes the picker", vim.wait(2000, function()
      return #(Snacks.picker.get() or {}) == 0
    end, 50))
    -- The keys wait in the typeahead buffer until Neovim reads them: run them now.
    vim.api.nvim_feedkeys("", "mx", false)
    check("Enter on a map entry runs its keys", vim.wait(3000, function()
      return vim.wo.wrap ~= wrap_before
    end, 50))
  end

  -- 8b. A map that exists only in the buffer of the user (LSP and gitsigns keys are like this):
  -- Enter runs it in the window and the buffer the search started from, even when picker.main
  -- is another window.
  local other_win = vim.api.nvim_get_current_win()
  vim.cmd("vnew")
  local scratch_win = vim.api.nvim_get_current_win()
  local scratch = vim.api.nvim_get_current_buf()
  local ran_in
  vim.keymap.set("n", "gd", function()
    ran_in = { buf = vim.api.nvim_get_current_buf(), win = vim.api.nvim_get_current_win() }
  end, { buffer = scratch })
  check("gd is not a global map", vim.api.nvim_buf_call(vim.api.nvim_create_buf(false, true), function()
    return vim.fn.maparg("gd", "n")
  end) == "")
  local local_item = find_item("Go to the definition")
  check("buffer-local map entry is runnable in its buffer", local_item and local_item.run == "gd")
  howto.search()
  local local_picker
  vim.wait(3000, function()
    local_picker = (Snacks.picker.get() or {})[1]
    return local_picker ~= nil and local_picker:count() > 150
  end, 50)
  check("picker for the buffer-local test is open", local_picker ~= nil)
  if local_picker and local_item then
    local_picker.main = other_win
    local_picker.opts.confirm(local_picker, local_item)
    check("Enter closes the picker (buffer-local)", vim.wait(2000, function()
      return #(Snacks.picker.get() or {}) == 0
    end, 50))
    vim.api.nvim_feedkeys("", "mx", false)
    check("Enter on a buffer-local map runs it", vim.wait(3000, function()
      return ran_in ~= nil
    end, 50))
    check("the map ran in the buffer of the user", ran_in ~= nil and ran_in.buf == scratch, vim.inspect(ran_in))
    check("the map ran in the window of the user", ran_in ~= nil and ran_in.win == scratch_win, vim.inspect(ran_in))
  end
  vim.cmd("only")

  -- 9. / in the home view opens the search, the way home returns to the home view
  howto.home()
  vim.api.nvim_feedkeys("/", "mx", false)
  local from_home = vim.wait(3000, function()
    return howto.home_win() == nil and #(Snacks.picker.get() or {}) > 0
  end, 50)
  check("/ in home opens the search", from_home)
  if from_home then
    local current = Snacks.picker.get()[1]
    vim.wait(2000, function()
      return current:count() > 150
    end, 50)
    current.opts.actions.howto_home(current)
    local back = vim.wait(3000, function()
      return howto.home_win() ~= nil and #(Snacks.picker.get() or {}) == 0
    end, 50)
    check("way home returns to the home view", back)
    howto.close()
  end

  -- 10. <leader>h
  local map = vim.fn.maparg("<leader>h", "n", false, true)
  check("<leader>h is mapped", next(map) ~= nil)
  check("<leader>h description", map.desc == "How do I… (cheatsheet)", map.desc)
  vim.api.nvim_feedkeys(vim.keycode("<leader>h"), "mx", false)
  local typed = vim.wait(3000, function()
    return howto.home_win() ~= nil
  end, 50)
  if not typed and map.callback then
    pcall(map.callback)
    typed = howto.home_win() ~= nil
    check("<leader>h typed with feedkeys", false, "which-key swallowed the keys; the callback works")
  end
  check("<leader>h opens the home view", typed)
  howto.close()

  -- 11. No error was raised
  local messages = vim.api.nvim_exec2("messages", { output = true }).output
  check("no error in :messages", not messages:find("E%d+:") and not messages:lower():find("error"), messages)
  check("v:errmsg is empty", vim.v.errmsg == "", vim.v.errmsg)
end

local function main()
  local ok, err = xpcall(run, debug.traceback)
  check("test run without a Lua error", ok, err)
  finish()
end

-- -c commands run before VimEnter, and LazyVim loads its keymaps on VeryLazy. Lazy fires VeryLazy on
-- UIEnter, which a headless Neovim never sends, so send it after VimEnter.
watchdog = vim.defer_fn(function()
  check("test finished in time", false)
  finish()
end, 180000)
vim.api.nvim_create_autocmd("User", {
  pattern = "VeryLazy",
  once = true,
  callback = function()
    vim.schedule(main)
  end,
})
vim.api.nvim_create_autocmd("VimEnter", {
  once = true,
  callback = function()
    vim.schedule(function()
      vim.api.nvim_exec_autocmds("UIEnter", { modeline = false })
    end)
  end,
})
LUA

HOWTO_CONFIG="$here/config" timeout 300 nvim -i NONE --headless -c "luafile $work/test.lua"
status=$?
echo
exit "$status"
