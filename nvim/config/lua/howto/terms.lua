-- Glossary: the words and the key notation this config and its docs use.
-- Row: { title, keys, explanation, label = word shown in the cheatsheet, al = aliases, home = short text }.
local M = {}

---@type table[]
local list = {}

-- stylua: ignore start
local rows = {
	{ "What is leader?", "<leader>", "The leader key is a prefix for your own commands. Here it is the Space bar. <leader>ff means: press Space, then f, then f. Press Space and wait to see the menu.", label = "leader", al = "space key;prefix;what is space;mapleader;leader key", home = "The Space bar. A prefix for most commands" },
	{ "What is localleader?", "<localleader>", "The local leader is a second prefix. Plugins use it for keys that only work in one kind of file or window. Here it is the backslash key. <localleader>r means: press backslash, then r.", label = "localleader", al = "maplocalleader;backslash;local leader", home = "The backslash key. A prefix for file-type keys" },
	{ "What does <C-x> mean?", "<C-x>", "Ctrl plus the key. <C-s> means hold Ctrl and press s. The letter case does not matter: <c-s> is the same.", label = "<C-x>", al = "ctrl;control;ctrl key;caret;^x", home = "Hold Ctrl and press x (<C-s> is Ctrl+s)" },
	{ "What does <A-x> or <M-x> mean?", "<A-x>", "Alt plus the key. <A-j> means hold Alt and press j. A and M both mean Alt. Some terminals need a setting to send Alt.", label = "<A-x>", al = "alt;meta;option;alt key", home = "Hold Alt and press x (A and M both mean Alt)" },
	{ "What does <S-x> mean?", "<S-x>", "Shift plus the key. <S-h> is Shift+h. For letters, Vim also writes it as a capital: H is the same as <S-h>.", label = "<S-x>", al = "shift;capital letter;uppercase key", home = "Hold Shift and press x (H means Shift+h)" },
	{ "What does <CR> mean?", "<CR>", "The Enter key. It is short for carriage return. You also see <Enter> and <Return>.", label = "<CR>", al = "enter;return;enter key", home = "The Enter key" },
	{ "What does <BS> mean?", "<BS>", "The Backspace key.", label = "<BS>", al = "backspace;delete key", home = "The Backspace key (goes up a level in which-key)" },
	{ "What does <Esc> mean?", "<Esc>", "The Escape key. It takes you back to Normal mode and cancels most pop-ups.", label = "<Esc>", al = "escape;esc key;exit", home = "The Escape key. Back to Normal mode" },
	{ "What does <Tab> mean?", "<Tab>", "The Tab key. In the key list, <leader><tab> means Space, then the Tab key.", label = "<Tab>", al = "tab key", home = "The Tab key" },
	{ "What is Normal mode?", "<Esc>", "The default mode. Keys are commands here, not text. Press Escape from any other mode to come back. Most of this guide is about Normal mode.", label = "Normal mode", al = "command mode;default mode;n", home = "Keys are commands. Escape gets you back here" },
	{ "What is Insert mode?", "i", "The mode for typing text. Press i (or a, o, A) from Normal mode to enter it. Press Escape to leave.", label = "Insert mode", al = "typing mode;edit mode;i", home = "Typing text. Press i to enter, Escape to leave" },
	{ "What is Visual mode?", "v", "The mode for selecting text. Press v for characters, Shift+v for lines, Ctrl+v for a block. Then press d, y or c to act on the selection.", label = "Visual mode", al = "selection mode;select;highlight mode;x mode", home = "Selecting text. v, Shift+v or Ctrl+v" },
	{ "What is Command mode?", ":", "The command line at the bottom. Press : in Normal mode, type a command such as :w and press Enter.", label = "Command mode", al = "colon commands;ex mode;command line;cmdline", home = "The : line at the bottom, for example :w", say = "type :, then the command, then Enter" },
	{ "What is a buffer?", "<leader>,", "A buffer is a file loaded in memory. Closing the window does not close the buffer. The open buffers show as tabs at the top. Space, comma lists them.", label = "buffer", al = "open file;loaded file", home = "A file loaded in Neovim. The tabs on top are buffers" },
	{ "What is a window?", "<C-w>", "A window is a view of a buffer. A split makes a new window. Several windows can show the same buffer.", label = "window", al = "split;pane;viewport", home = "A view of a buffer. A split makes a new one" },
	{ "What is a tab page?", "<leader><tab><tab>", "A tab page is a set of windows, like a workspace. It is not a file tab. The file tabs on top are buffers.", label = "tab page", al = "tab;tabpage;workspace", home = "A set of windows, not a file tab" },
	{ "What is an operator?", "d", "An operator is a command that waits for a motion or text object. d is delete, c is change, y is yank (copy). dw means delete a word.", label = "operator", al = "verb;d c y;action", home = "A verb such as d, c or y. It needs a motion" },
	{ "What is a motion?", "w", "A motion moves the cursor, for example w (next word) or $ (end of line). After an operator, it says how much text to act on.", label = "motion", al = "move;cursor movement;noun", home = "A key that moves the cursor, such as w or $" },
	{ "What is a text object?", "iw", "A text object is a piece of text with a meaning, for example iw (inner word), i\" (inside quotes) or ap (a paragraph). Use it after an operator.", label = "text object", al = "iw;inner;around;select inside", home = "A piece of text such as iw (word) or i\" (inside quotes)" },
	{ "What is a register?", "\"ayy", "A register is a named clipboard. Every delete and yank goes into one. The double quote key selects it: \"ayy copies a line into register a.", label = "register", al = "clipboard;yank storage;named clipboard", home = "A named clipboard. \"a selects register a" },
	{ "What is the root dir and the cwd?", "<leader>E", "The cwd is the folder you started Neovim in. The root dir is the project root that Neovim finds (for example the folder with .git). Space, e uses the root, Shift+e uses the cwd.", label = "root dir / cwd", al = "project root;working directory;current directory;pwd", home = "Project root (e) versus start folder (E)" },
	{ "What is which-key?", "<leader>", "A pop-up that lists the possible next keys. Press Space and wait a moment (0.2 seconds). Press a key to go in, Backspace to go back up one level, Escape to close it.", label = "which-key", al = "key menu;popup;key hints;discover keys", home = "The menu after Space. Backspace goes up a level" },
	{ "What is a count?", "3dd", "A number before a command. 3dd deletes three lines. 10j moves ten lines down. 2p pastes twice.", label = "count", al = "number prefix;repeat count;times", home = "A number before a command: 3dd, 10j" },
	{ "What is a keymap (mapping)?", "<leader>sk", "A keymap links a key sequence to an action. Space, s, k opens a picker with all keymaps of this Neovim.", label = "keymap", al = "mapping;keybinding;shortcut;binding", home = "A key linked to an action. Space, s, k lists them" },
	{ "What is a picker?", "<leader><space>", "A pop-up list with a search box. You type, the list shrinks, Enter picks. Space, Space is the file picker.", label = "picker", al = "fuzzy finder;search popup;snacks;telescope;fzf", home = "A pop-up list with a search box" },
}
-- stylua: ignore end

for _, row in ipairs(rows) do
	list[#list + 1] = {
		section = "Terms",
		title = row[1],
		keys = row[2],
		explanation = row[3],
		label = row.label,
		aliases = row.al and vim.split(row.al, ";", { plain = true }) or {},
		home = row.home,
		say = row.say,
		kind = "vim",
		mode = "",
		run = false,
		source = "term",
	}
end

---@return table[]
function M.list()
	return list
end

return M
