-- <leader>h opens the howto cheatsheet and search (lua/howto). The key hangs on snacks.nvim,
-- because the home window and the search picker are Snacks.
return {
	"folke/snacks.nvim",
	keys = {
		{
			"<leader>h",
			function()
				require("howto").home()
			end,
			desc = "How do I… (cheatsheet)",
		},
	},
}
