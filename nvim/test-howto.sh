#!/bin/bash
# Headless test of the howto plugin (nvim/config/lua/howto) against the real, linked Neovim config.
# Run it after any change to nvim/config/lua/howto/ or nvim/config/lua/plugins/howto.lua:
#   bash nvim/test-howto.sh
# Exits non-zero when a check fails. The first run may be slow while plugins load.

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

  for _, entry in ipairs(entries) do
    local skip = entry.needs and vim.fn.executable(entry.needs) == 0
    if not skip and entry.kind == "map" then
      local mode = entry.mode:sub(1, 1)
      for _, alternative in ipairs(spell.alternatives(entry.keys)) do
        local map = vim.fn.maparg(spell.expand_leaders(alternative), mode, false, true)
        check("map " .. alternative .. " (" .. mode .. ") resolves for " .. entry.title, next(map) ~= nil)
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
  for _, entry in ipairs(howto.static_entries()) do
    if entry.home then
      check("cheatsheet shows " .. entry.title, text:find(entry.home, 1, true) ~= nil)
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

HOWTO_CONFIG="$here/config" nvim --headless -c "luafile $work/test.lua"
status=$?
echo
exit "$status"
