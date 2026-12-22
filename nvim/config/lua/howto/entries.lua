-- Hand-written "how do I" entries. This is the single source for the cheatsheet and the search.
--
-- Row: { title, keys, explanation, <options> }. Options:
--   al    search aliases, separated by ";"
--   home  text for the cheatsheet line; an entry without it appears only in the search
--   kind  "map" (a real map in each mode of the entry, the test checks it with maparg),
--         "lsp" | "git" (buffer-local, the test greps the plugin source for the key),
--         "tree" (Neo-tree key: add the expected command to tree_commands in test-howto.sh),
--         "vim" (built in to Vim, the default; ":" entries are checked with exists(":cmd"))
--   mode  Vim mode letters, default "n"
--   say   spelled-out text when the automatic spelling would not read well
--   run   false: Enter in the search must not run these keys
--   needs an executable the map needs (lazygit)
local M = {}

---@type table[]
local list = {}

---@param section string
---@param kind string default kind of the rows
---@param rows table[]
local function add(section, kind, rows)
	for _, row in ipairs(rows) do
		list[#list + 1] = {
			section = section,
			title = row[1],
			keys = row[2],
			explanation = row[3],
			aliases = row.al and vim.split(row.al, ";", { plain = true }) or {},
			home = row.home,
			kind = row.kind or kind,
			mode = row.mode or "n",
			say = row.say,
			run = row.run,
			needs = row.needs,
			source = "entry",
		}
	end
end

-- stylua: ignore start
add("File tree", "tree", {
	{ "Open or close the file tree", "<leader>e", "Toggles the Neo-tree file tree on the left. It starts in the project root. Press the same keys again to close it.", kind = "map", al = "explorer;neotree;sidebar;project files;nerdtree;show tree;toggle tree", home = "Toggle the file tree (project root)" },
	{ "Open the file tree in the current folder", "<leader>E", "Like the first one, but the tree starts in the folder Neovim was started in (the cwd), not the project root.", kind = "map", al = "explorer cwd;tree here", home = "Toggle the file tree (current folder)" },
	{ "Jump between the tree and the editor", "<C-h> / <C-l>", "Ctrl+h moves to the window on the left (the tree). Ctrl+l moves to the window on the right (your file). These keys work for every window.", kind = "map", al = "focus tree;go to tree;back to editor;switch window", home = "Go to the tree / back to the file" },
	{ "Create a file in the tree", "a", "Put the cursor on a folder or a file in the tree and press a. Type the name and press Enter. End the name with / to make a folder. A name like src/lib/x.lua makes the folders on the way. It only works inside the tree window (Space, e first).", al = "new file;touch;make file;add file;create file", home = "New file (end the name with / for a folder)" },
	{ "Create a folder in the tree", "A", "Press Shift+a on a folder in the tree, type the folder name and press Enter.", al = "mkdir;new folder;new directory;add folder", home = "New folder" },
	{ "Rename a file in the tree", "r", "Press r on the file, edit the name and press Enter. Neovim updates the open buffer and the language server.", al = "rename;move file name", home = "Rename" },
	{ "Rename a file but keep the extension", "b", "Press b on the file. Only the part before the extension is offered for editing.", al = "rename basename" },
	{ "Delete a file in the tree", "d", "Press d on the file or folder. Neo-tree asks you to confirm before it deletes.", al = "remove file;rm;delete folder", home = "Delete (asks first)" },
	{ "Move a file to the trash", "T", "Press Shift+t to send the item to the system trash instead of deleting it for good. This needs a trash command on the machine. If nothing happens, use d.", al = "trash;recycle bin" },
	{ "Copy a file in the tree (copy and paste)", "y", "Press y on a file to mark it for copy. Move to a folder and press p to paste it there.", al = "duplicate file;yank file;copy file", home = "Mark for copy (then p to paste)" },
	{ "Cut a file in the tree (move with paste)", "x", "Press x on a file to mark it for cut. Move to the target folder and press p. This moves the file.", al = "move file;cut file", home = "Mark for move (then p to paste)" },
	{ "Paste a file in the tree", "p", "Puts the file marked with y or x into the folder under the cursor.", al = "paste file", home = "Paste the marked file here" },
	{ "Clear the copy or cut mark in the tree", "<C-r>", "Press Ctrl+r in the tree to forget what you marked with y or x.", al = "clear clipboard" },
	{ "Copy a file to a new path", "c", "Press c on a file. Type the new path in the prompt and press Enter.", al = "copy as;duplicate as", home = "Copy to a new name or path" },
	{ "Move a file to a new path", "m", "Press m on a file. Type the new path in the prompt and press Enter.", al = "move to folder;relocate", home = "Move to a new path" },
	{ "Copy the file path to the clipboard", "Y", "Press Shift+y on a file in the tree. The full path goes into the system clipboard.", al = "yank path;copy path;path", home = "Copy the full path" },
	{ "Open a file with the system app", "O", "Press Shift+o in the tree. The file opens with your desktop default app (for example an image viewer).", al = "xdg-open;external;default app", home = "Open with the system app" },
	{ "Open a file or a folder in the tree", "<CR> / l", "Enter or l opens the file under the cursor. On a folder it expands it. Press h to close a folder again.", al = "open file;expand folder;enter folder", home = "Open the file / expand the folder" },
	{ "Close a folder in the tree", "h", "Folds the open folder under the cursor. On a file, it closes the folder that holds the file and moves the cursor to that folder.", al = "collapse folder;fold" },
	{ "Open a file in a vertical split from the tree", "s", "Press s on a file. It opens in a new window to the right.", al = "vsplit;side by side" },
	{ "Open a file in a horizontal split from the tree", "S", "Press Shift+s on a file. It opens in a new window below.", al = "split;below" },
	{ "Open a file in a new tab from the tree", "t", "Press t on a file. It opens in a new tab page.", al = "tab" },
	{ "Open a file in a window you pick", "w", "Press w on a file. Letters appear on your windows. Press the letter of the window that should show the file.", al = "window picker" },
	{ "Preview a file from the tree", "P", "Press Shift+p to show a preview of the file in a normal window, not a floating one. Press it again to close it.", al = "peek;look at file" },
	{ "Show hidden files in the tree", "H", "Press Shift+h in the tree to show or hide dotfiles and ignored files.", al = "dotfiles;gitignored;toggle hidden", home = "Show or hide hidden files" },
	{ "Search for a file in the tree", "/", "Press / in the tree and type part of a name. The tree shows only matches. Enter clears the filter and opens the file under the cursor. Shift+Enter keeps the filter and returns to the tree. Escape stops.", al = "filter tree;find in tree;fuzzy", home = "Filter the tree by name" },
	{ "Make a folder the tree root", ".", "Press . on a folder to make it the root of the tree.", al = "set root;cd;change root", home = "Make this folder the root" },
	{ "Go up one folder in the tree", "<BS>", "Press Backspace in the tree to move the root one folder up.", al = "parent folder;up;back", home = "Go up one folder" },
	{ "Jump to the next git change in the tree", "]g / [g", "Moves the cursor to the next or previous file that has git changes.", al = "modified files;git changes", home = "Next / previous git change" },
	{ "Collapse all folders in the tree", "z", "Press z in the tree to close every open folder.", al = "close all;fold all" },
	{ "Refresh the tree", "R", "Press Shift+r to read the disk again. Use it if the tree shows old files.", al = "reload tree;update tree" },
	{ "Switch the tree view (files, buffers, git)", "< / >", "The top of the tree shows tabs. Press > for the next view and < for the previous one.", al = "tree source;git status tree;buffers tree" },
	{ "Close the file tree window", "q", "Press q in the tree to close it. Space, e opens it again.", al = "hide tree;quit tree", home = "Close the tree" },
	{ "Show all file tree keys", "?", "Press ? in the tree to see every key the tree knows.", al = "tree help;tree keys", home = "Show all tree keys" },
	{ "Show git changes in a tree", "<leader>ge", "Opens the tree with only the files that git sees as changed.", kind = "map", al = "git explorer;changed files" },
	{ "Show open buffers in a tree", "<leader>be", "Opens the tree with only the files that are open in Neovim.", kind = "map", al = "buffer explorer;open files" },
})

add("Find and open", "map", {
	{ "Find a file by name", "<leader><space>", "Opens a picker. Type part of a file name, move with Ctrl+j and Ctrl+k, press Enter to open the file. It searches the project root.", al = "fuzzy find;open file;find files;file picker;ctrl p", home = "Find a file by name" },
	{ "Find a file by name (same as above)", "<leader>ff", "The same file picker as Space, Space. Both keys work.", al = "find files;open file" },
	{ "Find a file in the current folder only", "<leader>fF", "The file picker, but it searches the folder Neovim was started in (cwd), not the project root.", al = "files cwd" },
	{ "Find a file tracked by git", "<leader>fg", "The file picker, limited to files that git knows about.", al = "git files" },
	{ "Search text in all files", "<leader>/", "Live grep. Type text and the picker shows every line in the project that matches. Press Enter to jump there.", al = "grep;ripgrep;find in files;search project;rg", home = "Search text in all files (grep)" },
	{ "Search text in all files (alternative)", "<leader>sg", "The same live grep as Space, /.", al = "grep" },
	{ "Open a recent file", "<leader>fr", "Lists files you opened before. Type to filter, press Enter to open.", al = "history;oldfiles;mru;last files", home = "Open a recent file" },
	{ "Switch to an open buffer", "<leader>,", "Lists the files that are open in Neovim. Pick one to switch to it.", al = "buffers;open files;switch file", home = "Switch between open files" },
	{ "Search for the word under the cursor", "<leader>sw", "Greps the project for the word under the cursor. With a selection in Visual mode, it greps the selected text.", mode = "nx", al = "grep word;find usages;star", home = "Grep the word under the cursor" },
	{ "Search and replace in all files", "<leader>sr", "Opens the grug-far window. Type the search text and the replacement. It shows the matches, and the help line at the top of the window lists the keys to apply them.", mode = "nx", al = "replace in project;find and replace;sed;refactor", home = "Search and replace in the project" },
	{ "Reopen the last search", "<leader>sR", "Brings back the last picker with your query and the position in the list.", al = "resume;last picker;again", home = "Resume the last picker" },
	{ "Search the keymaps", "<leader>sk", "Lists every key Neovim knows. Type to filter. Enter runs the highlighted key.", al = "find key;which key;shortcuts;bindings", home = "Search all keymaps" },
	{ "Create a new empty file (buffer)", "<leader>fn", "Opens an empty buffer with no name. Save it with :w name.txt. Ctrl+s works only after the file has a name: on a new buffer it gives the error E32, no file name.", al = "new buffer;new file;scratch;untitled", home = "New empty buffer" },
	{ "Open a config file", "<leader>fc", "The file picker, but it lists the files of your Neovim config.", al = "nvim config;settings;edit config" },
	{ "Find in command history", "<leader>:", "Lists the commands you typed before. Enter puts the one you pick on the command line. Press Enter again to run it.", al = "command history;previous commands" },
	{ "Search lines in the current file", "<leader>sb", "Lists every line of the current buffer. Type to filter, Enter jumps to the line.", al = "find in file;lines;buffer lines", home = "Search lines in this file" },
	{ "Find a symbol in the file (function, class)", "<leader>ss", "Lists the functions, classes and variables of the file, from the language server. Needs a language server for the file.", kind = "lsp", al = "outline;symbols;functions" },
	{ "Show all diagnostics (errors and warnings)", "<leader>sd", "Lists every error and warning in the project in a picker.", al = "errors;warnings;problems" },
	{ "Search the marks", "<leader>sm", "Lists your marks (set with m and a letter). Enter jumps to the mark.", al = "bookmarks;marks" },
	{ "Search the registers", "<leader>s\"", "Lists what is in the registers (copies, deletes). Enter copies the entry into the default register (the system clipboard here), so p pastes it. It does not paste by itself.", al = "clipboard history;yank history;registers" },
	{ "Show the jump list", "<leader>sj", "Lists the places you jumped from. Enter takes you back there.", al = "jumps;history;back" },
	{ "Show the undo history", "<leader>su", "Opens the undo tree as a picker. Pick a point to go back to it.", al = "undotree;history;revert" },
	{ "Open a terminal", "<leader>ft", "Opens a floating terminal in the project root. Press Ctrl+/ to hide it.", al = "shell;console;command line;term" },
})

add("Buffers and windows", "map", {
	{ "Go to the next or previous file (buffer)", "<S-l> / <S-h>", "Shift+l goes to the next open file. Shift+h goes to the previous one. The open files show as tabs at the top.", al = "next tab;previous tab;cycle buffers;switch file", home = "Next / previous open file" },
	{ "Go back to the last file", "<leader>bb", "Switches to the file you had open before this one. Press again to switch back.", al = "alternate;toggle buffer;previous file" },
	{ "Close the current file (delete buffer)", "<leader>bd", "Closes the buffer and keeps the window layout.", al = "close file;close buffer;close tab", home = "Close this file" },
	{ "Close all other files", "<leader>bo", "Closes every buffer except the current one.", al = "close others;only this buffer", home = "Close all other files" },
	{ "Split the window to the right", "<leader>|", "Opens a second window to the right with the same file.", al = "vsplit;vertical split;side by side", home = "Split to the right" },
	{ "Split the window below", "<leader>-", "Opens a second window below with the same file.", al = "split;horizontal split", home = "Split below" },
	{ "Move between windows", "<C-h> / <C-j> / <C-k> / <C-l>", "Ctrl with h, j, k or l moves to the window on the left, below, above or right.", al = "focus window;navigate;pane", home = "Move to the window left / down / up / right" },
	{ "Close the current window", "<leader>wd", "Closes the window. The file stays open as a buffer.", al = "close split;close pane", home = "Close this window" },
	{ "Zoom the current window", "<leader>wm", "Makes the current window fill the screen. Press again to restore the layout.", al = "maximize;fullscreen;zoom", home = "Maximize or restore the window" },
	{ "Resize a window", "<C-Up> / <C-Down> / <C-Left> / <C-Right>", "Ctrl with an arrow key makes the window taller, shorter, narrower or wider.", al = "make bigger;make smaller;size" },
	{ "Save the file", "<C-s>", "Saves the current file. It works in Normal, Insert and Visual mode and returns you to Normal mode.", mode = "nixs", al = "write;save;ctrl s", home = "Save the file" },
	{ "Open a new tab page", "<leader><tab><tab>", "Opens a new tab page. A tab page is a full set of windows. Space, Tab, d closes it.", al = "new tab;tabpage" },
	{ "Go to the next tab page", "<leader><tab>]", "Switches to the next tab page. Space, Tab, [ goes to the previous one.", al = "next tab" },
	{ "Close the current tab page", "<leader><tab>d", "Closes the tab page with all its windows.", al = "close tab" },
	{ "Quit Neovim", "<leader>qq", "Closes every window and leaves Neovim. It asks first if a file has unsaved changes.", al = "exit;close all;leave", home = "Quit Neovim", run = false },
	{ "Restore the last session", "<leader>qs", "Opens the files and layout you had in this folder the last time you left Neovim.", al = "session;restore;reopen files", home = "Restore the session of this folder" },
})

add("Code and LSP", "lsp", {
	{ "Go to the definition", "gd", "Jumps to where the name under the cursor is defined. Press Ctrl+o to jump back.", al = "definition;jump to source;declaration", home = "Go to the definition" },
	{ "Find all references", "gr", "Lists every place that uses the name under the cursor.", al = "usages;callers;find usages", home = "Find all uses" },
	{ "Go to the implementation", "gI", "Jumps to the implementation of an interface or abstract method.", al = "implementation;implements", home = "Go to the implementation" },
	{ "Go to the type definition", "gy", "Jumps to the type of the thing under the cursor.", al = "type;definition of type" },
	{ "Show documentation for the thing under the cursor", "K", "Shows a floating window with the docs or the type. Press K again to move into it, q to close it.", al = "hover;docs;help;documentation", home = "Show docs (hover)" },
	{ "Show code actions (quick fix)", "<leader>ca", "Lists the fixes and refactors the language server offers for the cursor line. Works in Visual mode too.", mode = "nx", al = "quick fix;fix error;import;refactor;lightbulb", home = "Code actions (quick fix, import)" },
	{ "Rename a symbol everywhere", "<leader>cr", "Type a new name for the variable or function under the cursor. The language server renames every use.", al = "refactor rename;rename variable;rename function", home = "Rename the symbol everywhere" },
	{ "Rename the current file", "<leader>cR", "Renames the current file and fixes imports, if the language server supports it.", al = "rename file;move file", home = "Rename this file" },
	{ "Format the file", "<leader>cf", "Formats the file, or the selection in Visual mode. Autoformat on save is off in this config, so use this key.", kind = "map", mode = "nx", al = "prettier;indent;beautify;lint fix", home = "Format the file or selection" },
	{ "Jump to the next or previous diagnostic", "]d / [d", "Moves to the next or previous error, warning or hint and shows it.", kind = "map", al = "next error;previous problem;diagnostics", home = "Next / previous diagnostic" },
	{ "Jump to the next or previous error", "]e / [e", "Like ]d, but it skips warnings and hints.", kind = "map", al = "next error;errors only", home = "Next / previous error" },
	{ "Jump to the next or previous warning", "]w / [w", "Like ]d, but only for warnings.", kind = "map", al = "next warning" },
	{ "Show the diagnostic on this line", "<leader>cd", "Opens a floating window with the full text of the errors on the cursor line.", kind = "map", al = "line error;why error;show error", home = "Show the error text for this line" },
	{ "Show all errors and warnings in a list", "<leader>xx", "Opens a Trouble list at the bottom with every diagnostic. Press Enter on a line to jump. Press the keys again to close it.", kind = "map", al = "problems;trouble;diagnostics list", home = "List all errors and warnings" },
	{ "Show the symbols of the file in a sidebar", "<leader>cs", "Opens a list of the functions and classes in the file, next to the file.", kind = "map", al = "outline;structure;symbols", home = "Outline of the file" },
	{ "Install a language server or formatter", "<leader>cm", "Opens Mason, the installer for language servers, formatters and linters. Press i on an item to install it.", kind = "map", al = "mason;install lsp;install formatter", home = "Install tools (Mason)" },
	{ "Show the language server status", "<leader>cl", "Shows which language servers run for this file and their settings.", al = "lsp info;lsp status;server running" },
	{ "Jump to the next or previous use of the word", "]] / [[", "Moves to the next or previous use of the same word in this file. Needs a language server.", al = "next reference;word usage" },
	{ "Open the quickfix list", "<leader>xq", "Shows the quickfix list (for example results of a search or build). ]q and [q move through it.", kind = "map", al = "quickfix;build errors" },
})

add("Editing", "vim", {
	{ "Comment or uncomment a line", "gcc", "Toggles a comment on the current line. In Visual mode, select lines and press gc. Use a count: 3gcc comments three lines.", kind = "map", al = "toggle comment;uncomment;comment out;slash slash", home = "Comment the line (gc in Visual mode)" },
	{ "Comment the selected lines", "gc", "In Visual mode, gc toggles a comment on the selected lines. In Normal mode, it waits for a motion, for example gcap for a paragraph.", kind = "map", mode = "x", al = "comment selection;comment block" },
	{ "Add a comment on the line below or above", "gco / gcO", "gco opens a new line below with a comment ready to type. gcO does the same above.", kind = "map", al = "new comment;note" },
	{ "Move a line or a selection up or down", "<A-j> / <A-k>", "Alt+j moves the line down and Alt+k moves it up. It also works on a Visual selection. Your terminal must send Alt as Escape.", kind = "map", mode = "nxi", al = "swap lines;drag line;move line;reorder", home = "Move the line down / up" },
	{ "Indent or unindent the selection", "> / <", "In Visual mode, > indents and < unindents. The selection stays active, so press it again to repeat.", kind = "map", mode = "x", al = "tab;shift right;shift left;indent", home = "Indent / unindent the selection (Visual mode)" },
	{ "Jump anywhere on screen with two keys", "s", "Press s, type one or two letters of the target text, then press the label that appears on the match. The cursor jumps there.", kind = "map", mode = "nxo", al = "flash;easymotion;hop;leap;jump", home = "Jump anywhere (flash)" },
	{ "Select a code block with the syntax tree", "S", "Press Shift+s, then a label. It selects the whole syntax block (a function, an if, a table) at that label.", kind = "map", mode = "nxo", al = "treesitter select;select function;select block" },
	{ "Toggle the floating terminal", "<c-/>", "Shows or hides a floating terminal in the project root. Inside the terminal, press Ctrl+backslash and then Ctrl+n to get to Normal mode.", kind = "map", mode = "nt", al = "shell;console;ctrl slash;term", home = "Toggle the terminal" },
	{ "Undo", "u", "Reverts the last change. Press it again to go further back.", al = "ctrl z;revert;go back;oops", home = "Undo" },
	{ "Redo", "<C-r>", "Applies a change that you undid with u. It is Ctrl+r, in Normal mode.", al = "ctrl y;redo;forward", home = "Redo" },
	{ "Repeat the last change", ".", "Repeats the last editing command, for example the last dd or ciw. It is the most useful key in Vim.", al = "again;repeat", home = "Repeat the last change" },
	{ "Change the word under the cursor", "ciw", "Deletes the word and starts Insert mode, so you can type a new word. Press Escape when done. c is change, i is inner, w is word.", al = "replace word;edit word;rename word", home = "Change the word under the cursor" },
	{ "Change the text inside quotes", "ci\"", "Deletes everything between the quotes and starts Insert mode. The cursor can be anywhere on the line. Use ci' for single quotes.", al = "replace string;edit string;change quotes", home = "Change the text inside quotes" },
	{ "Delete the line", "dd", "Deletes the whole line and keeps it in the register, so you can paste it. 3dd deletes three lines.", al = "remove line;cut line;delete row", home = "Delete the line (also cuts it)" },
	{ "Copy the line", "yy", "Copies (yanks) the whole line. Paste it with p. Yanks go to the system clipboard in this config.", al = "yank line;copy line;duplicate line", home = "Copy the line" },
	{ "Paste", "p", "Pastes after the cursor, or below the line if you copied whole lines. Shift+p pastes before the cursor.", al = "put;insert clipboard;ctrl v", home = "Paste (Shift+p pastes before)" },
	{ "Paste before the cursor", "P", "Pastes before the cursor, or above the line if you copied whole lines.", al = "put before;paste above" },
	{ "Delete one character", "x", "Deletes the character under the cursor.", al = "delete char;remove letter;backspace" },
	{ "Replace one character", "r", "Press r and then the new character. It replaces the one under the cursor and stays in Normal mode.", al = "substitute char" },
	{ "Delete to the end of the line", "D", "Deletes from the cursor to the end of the line. Shift+c does the same and starts Insert mode.", al = "delete rest;cut to end;clear line end" },
	{ "Change the whole line", "cc", "Clears the line and starts Insert mode, keeping the indent.", al = "replace line;rewrite line;substitute line" },
	{ "Join the next line to this one", "J", "Press Shift+j to pull the next line up to the end of the current line, with one space between.", al = "merge lines;join;unwrap" },
	{ "Indent or unindent the line", ">>", "Indents the current line. << removes one indent. With a count, 3>> indents three lines.", al = "tab line;shift line;indent line" },
	{ "Auto-indent the line", "==", "Fixes the indent of the line by the rules of the language. gg=G fixes the whole file.", al = "reindent;fix indent" },
	{ "Switch the case of a letter", "~", "Changes the character under the cursor between upper and lower case and moves right. gUiw makes a word upper case and guiw lower case.", al = "uppercase;lowercase;capitalize;toggle case" },
	{ "Select all text in the file", "ggVG", "Goes to the first line (gg), starts line-wise Visual mode (V) and goes to the last line (G).", al = "select everything;ctrl a;all" },
	{ "Copy the whole file to the clipboard", ":%y", "Copies every line. Yanks already go to the system clipboard here, so this is enough.", al = "yank file;copy all;copy everything" },
})

add("Git", "git", {
	{ "Open lazygit", "<leader>gg", "Opens lazygit, a terminal UI for git, in a floating window in the project root. Press q to close it.", kind = "map", needs = "lazygit", al = "git ui;commit;stage;push;pull;branch", home = "Open lazygit (stage, commit, push)" },
	{ "Show git status in a picker", "<leader>gs", "Lists the changed files. Enter opens the file.", kind = "map", al = "changed files;modified;status", home = "Changed files (git status)" },
	{ "Show the git diff hunks in a picker", "<leader>gd", "Lists every changed hunk in the project. Enter jumps to it.", kind = "map", al = "diff;changes;what changed", home = "All changed hunks (git diff)" },
	{ "Jump to the next or previous change in the file", "]h / [h", "Moves to the next or previous git hunk (a block of changed lines) in the current file. ]H and [H go to the last and first hunk.", al = "next hunk;previous hunk;next change", home = "Next / previous hunk" },
	{ "Preview the change under the cursor", "<leader>ghp", "Shows the old text of the hunk under the cursor inline, so you see what you changed.", al = "hunk preview;diff hunk;see change", home = "Preview the hunk" },
	{ "Stage the hunk under the cursor", "<leader>ghs", "Adds the changed block under the cursor to the next commit. In Visual mode it stages the selected lines.", mode = "nx", al = "git add hunk;stage change", home = "Stage the hunk" },
	{ "Reset (undo) the hunk under the cursor", "<leader>ghr", "Throws away your change in the hunk and brings back the committed text. In Visual mode it resets the selected lines.", mode = "nx", al = "revert hunk;discard change;git checkout hunk", home = "Reset the hunk (discard the change)" },
	{ "Show who changed this line (blame)", "<leader>ghb", "Shows the commit that last changed the line under the cursor.", al = "git blame;who wrote;author;blame line", home = "Blame the current line" },
	{ "Show the commit history of the line", "<leader>gb", "Opens a picker with the commits that touched the cursor line. It is the Snacks picker, not the gitsigns blame.", kind = "map", al = "git log line;line history" },
	{ "Show the commit history of the file", "<leader>gf", "Lists the commits that changed the current file.", kind = "map", al = "file history;git log file" },
	{ "Show the git log", "<leader>gl", "Lists the recent commits of the repository.", kind = "map", al = "commits;history;log" },
	{ "Open the file on GitHub", "<leader>gB", "Opens the current file and line on the web page of the remote, in your browser. In Visual mode it links the selected lines.", kind = "map", mode = "nx", al = "browse;github;remote;permalink" },
	{ "Stage the whole file", "<leader>ghS", "Adds every change of the current buffer to the next commit.", al = "git add file" },
})

add("Toggles", "map", {
	{ "Toggle line wrap", "<leader>uw", "Turns word wrap on or off for the current window.", al = "wrap;word wrap;long lines;soft wrap", home = "Wrap long lines on / off" },
	{ "Toggle format on save", "<leader>uf", "Turns autoformat on or off. It is off in this config, so this turns it on for this session.", al = "autoformat;format on save;prettier", home = "Format on save on / off" },
	{ "Toggle relative line numbers", "<leader>uL", "Switches the line numbers between absolute and relative to the cursor. Relative numbers help with counts like 5j.", al = "relative number;line numbers", home = "Relative line numbers on / off" },
	{ "Toggle zen mode", "<leader>uz", "Hides the distractions and centres the file in a narrow window. Press again to leave.", al = "focus;distraction free;zen", home = "Zen mode (focus on one file)" },
	{ "Toggle line numbers", "<leader>ul", "Shows or hides the line numbers.", al = "numbers;gutter" },
	{ "Toggle spell check", "<leader>us", "Turns spell checking on or off. Misspelled words are underlined. Press z= on a word for fixes.", al = "spelling;typo" },
	{ "Toggle diagnostics", "<leader>ud", "Shows or hides the error and warning marks.", al = "hide errors;lint" },
	{ "Toggle inlay hints", "<leader>uh", "Shows or hides the type hints that the language server adds inside the code.", al = "type hints;parameter hints" },
	{ "Change the color scheme", "<leader>uC", "Opens a picker with the color schemes. The editor previews each one while you move.", al = "theme;colors;colorscheme" },
	{ "Clear the search highlight and redraw", "<leader>ur", "Removes the yellow marks of the last search and redraws the screen. Escape does the same for the search marks.", al = "nohl;noh;remove highlight;clear search" },
	{ "Open the plugin manager", "<leader>l", "Opens Lazy. It lists the plugins and lets you update or clean them. Press q to close it.", al = "lazy;plugins;update plugins;install plugin", home = "Plugin manager (Lazy)" },
	{ "Dismiss the notifications", "<leader>un", "Hides all notification pop-ups now.", al = "notifications;messages;clear" },
	{ "Show the notification history", "<leader>n", "Lists the messages that Neovim showed before. Use it when a message disappeared too fast.", al = "messages;log;errors;history" },
})

add("Get help", "map", {
	{ "Find out how to do something in Neovim", "<leader>h", "Opens this guide. The home view lists the daily keys. Press / to search by words, for example 'new file'.", al = "help;cheatsheet;how do i;learn;tutorial;guide;howto", home = "This cheatsheet. Press / inside it to search", run = false },
	{ "Show what a key does (which-key popup)", "<leader>", "Press Space and wait a moment (0.2 seconds). A popup lists the next key and what it does. Press a letter to go in, Backspace to go one level up, Escape to close.", kind = "vim", al = "which key;popup;menu;what keys;explore;discover", home = "Press Space and wait: a menu shows the next keys", run = false },
	{ "Show the keys for the current buffer", "<leader>?", "Opens the which-key popup with the keys that work in the current file or window, for example the keys of the tree.", al = "local keys;buffer keymaps;what can i press", home = "Show the keys that work here" },
	{ "Search the Neovim help pages", "<leader>sh", "Opens a picker with every help page. Press Enter to read it. Press q to close the help window.", al = "documentation;manual;docs;vim help;:help", home = "Search the help pages" },
	{ "Search all commands", "<leader>sC", "Lists every command that starts with a colon, for example :Lazy. Enter puts it on the command line. Press Enter again to run it.", al = "commands;ex commands;colon", home = "Search all : commands" },
	{ "Find out what a key is mapped to", ":verbose nmap <leader>ff", "Type the command with the key you want. It prints what the key does and which file set it. Use imap for Insert mode and vmap for Visual mode.", kind = "vim", al = "who set this key;find mapping;key conflict;where is key defined", home = "Find where a key is defined" },
	{ "Check the health of the setup", ":checkhealth", "Runs the health checks of Neovim and its plugins and lists what is missing or wrong.", kind = "vim", al = "health;doctor;diagnose;broken;something wrong", home = "Check the setup for problems" },
	{ "Read the help for a word", ":help word", "Replace word with a topic, for example :help registers. Use the Tab key to complete names.", kind = "vim", al = "manual;docs;vim help" },
	{ "Look up a plugin spec in the config", "<leader>sp", "Lists the plugins and jumps to their spec. Use it to see how a plugin is set up.", al = "plugin spec;plugin config;where is plugin" },
})

add("Moving around", "vim", {
	{ "Move the cursor", "h / j / k / l", "h is left, j is down, k is up, l is right. They keep your hands on the home row. Arrow keys also work.", al = "arrows;navigate;cursor" },
	{ "Move by word", "w / b / e", "w jumps to the start of the next word. b jumps back to the start of a word. e jumps to the end of a word.", al = "next word;previous word;word end" },
	{ "Go to the start or end of the line", "0 / ^ / $", "0 goes to column 1. ^ goes to the first non-blank character. $ goes to the end of the line.", al = "home;end;line start;line end" },
	{ "Go to the top or bottom of the file", "gg / G", "gg goes to the first line. Shift+g goes to the last line. 42G goes to line 42.", al = "start of file;end of file;first line;last line;top;bottom" },
	{ "Go to a line number", "42G", "Type the line number and then Shift+g. You can also type :42 and Enter.", al = "goto line;jump to line;line number" },
	{ "Jump to the matching bracket", "%", "On a bracket, jumps to its partner. It works for (), [] and {}.", al = "matching paren;match bracket;other end" },
	{ "Jump by paragraph", "{ / }", "} moves to the next blank line and { moves to the previous blank line.", al = "paragraph;blank line;block" },
	{ "Jump to a character in the line", "f", "Press f and a character. The cursor goes to the next such character on the line. t stops before it. Press ; for the next match and , to go back.", al = "find char;till;in line;jump to letter" },
	{ "Scroll half a page", "<C-d> / <C-u>", "Ctrl+d scrolls down half a page. Ctrl+u scrolls up half a page. The cursor moves with the text.", al = "page down;page up;scroll" },
	{ "Put the cursor line in the middle of the screen", "zz", "Scrolls the text so the cursor line is in the middle. zt puts it at the top. zb puts it at the bottom.", al = "center;scroll cursor" },
	{ "Jump back to where you were", "<C-o> / <C-i>", "Ctrl+o goes to the previous place in the jump list. Ctrl+i goes forward. They work like back and forward in a browser.", al = "back;forward;jump list;previous location" },
	{ "Open the file under the cursor", "gf", "Opens the file whose name is under the cursor, for example in an import or a path.", al = "open path;follow path;goto file" },
	{ "Open the link under the cursor", "gx", "Opens the URL or file under the cursor with the system app.", al = "open url;browser;link" },
	{ "Go to where you last typed", "gi", "Goes to the place where you last left Insert mode and starts Insert mode again.", al = "last insert;resume typing" },
})

add("Modes", "vim", {
	{ "Go back to Normal mode", "<Esc>", "Escape leaves Insert, Visual and Command mode. In this config it also clears the search highlight.", al = "exit insert;stop typing;cancel;normal mode;jk" },
	{ "Start typing (Insert mode)", "i", "Insert mode starts before the cursor. a starts after the cursor.", al = "insert;edit;type;append" },
	{ "Start typing at the end of the line", "A", "Moves to the end of the line and starts Insert mode. I does the same at the start of the line.", al = "append;end of line;add at end" },
	{ "Open a new line and start typing", "o / O", "o opens a line below the cursor. Shift+o opens a line above. Both start Insert mode.", al = "new line;add line;below;above;insert line" },
	{ "Select text (Visual mode)", "v", "v selects by character. Shift+v selects whole lines. Ctrl+v selects a block (a rectangle). Move to extend, then press an operator like d, y or c.", al = "select;highlight;selection;visual" },
	{ "Select whole lines", "V", "Starts line-wise Visual mode. Move with j and k, then press d to delete or y to copy.", al = "select line;line select" },
	{ "Select a rectangle (block)", "<C-v>", "Starts block Visual mode. Press I to type text at the start of every selected line, or A for the end. Press Escape to apply it.", al = "column select;multi cursor;block;vertical select;edit many lines" },
	{ "Select the last selection again", "gv", "Re-selects the area you had in Visual mode before.", al = "reselect;previous selection" },
	{ "Run a command (Command mode)", ":", "Type a colon to open the command line at the bottom. Type a command and press Enter. Escape cancels.", al = "command mode;ex;colon;run command" },
})

add("Text objects and operators", "vim", {
	{ "Select or change a word", "iw / aw", "iw is the word under the cursor. aw is the word with the space after it. Use them after an operator, for example diw, yaw or ciw.", al = "inner word;a word;text object" },
	{ "Select or change inside quotes", "i\" / a\"", "i\" is the text between the quotes. a\" includes the quotes. Try di\", ya\" or ci\". It works for single quotes and the backtick too.", al = "inner quotes;string;between quotes" },
	{ "Select or change inside brackets", "i( / a(", "i( is the text between the round brackets. Use ib for the same. Also i[ i{ and i<. Try di( or ci{.", al = "parentheses;parens;braces;between brackets;function arguments" },
	{ "Select or change a paragraph", "ip / ap", "ip is the paragraph under the cursor. ap includes the blank line after it. Try dap or yip.", al = "paragraph;block of lines" },
	{ "Select or change inside an HTML tag", "it / at", "it is the text between the tags. at includes the tags. Try cit.", al = "html tag;xml;element" },
	{ "Delete (operator d)", "d", "d waits for a motion or text object. dw deletes a word, d$ deletes to the end of the line, dap deletes a paragraph. The text is kept in a register.", al = "cut;remove;operator;delete" },
	{ "Change (operator c)", "c", "c deletes like d, then starts Insert mode. cw changes a word, c$ changes to the end of the line, ci( changes inside brackets.", al = "replace;edit;operator;change" },
	{ "Copy (operator y)", "y", "y yanks (copies). yw copies a word, y$ copies to the end of the line, yap copies a paragraph. Paste with p.", al = "yank;copy;operator" },
	{ "Use a count", "3dd", "A number before a command repeats it. 3dd deletes three lines. 5j moves five lines down. d2w deletes two words.", al = "repeat;times;number prefix;count" },
	{ "Change case with an operator", "gUiw", "gU makes text upper case and gu lower case. gUiw changes a word. g~ switches the case.", al = "uppercase word;lowercase word;capitalize" },
})

add("Search and replace", "vim", {
	{ "Search in the file", "/", "Type / and the text, then press Enter. Press n for the next match and Shift+n for the previous one. Escape clears the highlight.", say = "/, then type the text, then Enter", al = "find;search;look for;ctrl f" },
	{ "Search backwards in the file", "?", "Type ? and the text, then press Enter. It searches upward. n and Shift+n still mean next and previous.", say = "?, then type the text, then Enter", al = "search up;reverse search" },
	{ "Go to the next or previous match", "n / N", "n jumps to the next match of the last search. Shift+n jumps to the previous one.", al = "next result;previous result;find next" },
	{ "Search for the word under the cursor", "*", "Jumps to the next place with the same word. Shift+3 (#) searches backwards.", al = "find word;same word;next occurrence;hash" },
	{ "Replace text in the file", ":%s/old/new/g", "Replaces every old with new in the whole file. Add c at the end (:%s/old/new/gc) to confirm each one.", al = "substitute;find and replace;sed;replace all;search replace" },
	{ "Replace text on the current line", ":s/old/new/g", "Replaces old with new on the current line only.", al = "substitute line;replace in line" },
	{ "Replace the word under the cursor everywhere", ":%s/<C-r><C-w>/new/g", "On the command line, Ctrl+r then Ctrl+w pastes the word under the cursor. Type the new word and press Enter.", say = "type :%s/, then Ctrl+r then Ctrl+w, then /new/g, then Enter", al = "rename word;replace word" },
	{ "Clear the search highlight", ":noh", "Removes the highlight of the last search. Escape does it too in this config.", al = "no highlight;remove highlight;nohl" },
	{ "Replace only in a selection", ":s/old/new/g", "Select lines in Visual mode, press the colon and type s/old/new/g. The range of the selection is filled in for you.", say = "select lines, then :, then s/old/new/g, then Enter", al = "replace in selection" },
})

add("Macros, marks and registers", "vim", {
	{ "Record a macro", "qa", "Press q and a register letter, do your edits, then press q again. Run the macro with @a. @@ repeats the last macro.", say = "q, then a, then your edits, then q", al = "record;macro;automate;repeat many times" },
	{ "Play a macro", "@a", "Runs the macro stored in register a. 10@a runs it ten times.", al = "run macro;replay macro;play recording" },
	{ "Set a mark", "ma", "Marks the current place with the letter a. Jump back to it with the apostrophe key and a. Use capital letters for marks across files.", al = "bookmark;mark position;remember place" },
	{ "Jump to a mark", "'a", "Jumps to the line of mark a. Use the backtick key and a to jump to the exact column.", al = "go to mark;bookmark jump" },
	{ "Copy to the system clipboard", "\"+y", "Yanks to the system clipboard. In this config every yank already goes there, so plain y is enough.", say = "\", then +, then y", al = "clipboard;ctrl c;copy to other app" },
	{ "Paste from the system clipboard", "\"+p", "Pastes from the system clipboard. In Insert mode, use the paste key of your terminal.", say = "\", then +, then p", al = "clipboard;ctrl v;paste from other app" },
	{ "Use a named register", "\"ayy", "The double quote and a letter choose a register. The keys shown copy a line into register a, and \"ap pastes it. Use this to keep several copies.", say = "\", then a, then y, then y", al = "register;multiple clipboards;save copy" },
	{ "Show the registers", ":reg", "Lists what is in every register. Space, s, double quote shows the same in a picker.", al = "registers;clipboard contents;what did i yank" },
})

add("Folds and files", "vim", {
	{ "Fold or unfold code", "za", "Toggles the fold under the cursor. zc closes it and zo opens it.", al = "collapse;expand;fold;toggle fold" },
	{ "Open all folds", "zR", "Opens every fold in the file.", al = "unfold all;expand all" },
	{ "Close all folds", "zM", "Closes every fold in the file.", al = "fold all;collapse all" },
	{ "Save the file", ":w", "Writes the file to disk. Ctrl+s does the same in this config.", al = "write;save" },
	{ "Save and quit", ":wq", "Writes the file and closes the window. :x does the same but writes only if the file changed. ZZ works like :x.", al = "write quit;save exit;exit" },
	{ "Quit without saving", ":q!", "Closes the window and throws away unsaved changes. ZQ does the same.", al = "discard;force quit;exit without saving;abandon" },
	{ "Close the window", ":q", "Closes the current window. It stops if the file has unsaved changes.", al = "quit;close;exit" },
	{ "Save all files", ":wa", "Writes every changed buffer.", al = "write all;save everything" },
	{ "Open a file by path", ":e path/to/file", "Opens the file in the current window. Use Tab to complete the path.", al = "edit;open file;open path" },
	{ "Reload the file from disk", ":e!", "Throws away your changes and reads the file again.", al = "revert;reload;discard changes;refresh file" },
	{ "Save the file with a new name", ":saveas name", "Writes a copy under a new name and switches to it.", al = "save as;copy file;duplicate" },
	{ "Run a shell command", ":!ls", "Runs a shell command and shows the output. Replace ls with your command. For a long session use the terminal on Ctrl+/.", al = "bash;terminal command;run program" },
})

-- stylua: ignore end

---@return table[]
function M.list()
	return list
end

return M
