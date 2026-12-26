vim.keymap.set("n", "'", "`", { desc = "Use backticks for jumping to marks" })

-- Save
vim.keymap.set("n", "<leader>w", "<cmd>w<cr>", { desc = "Save file" })
vim.keymap.set("n", "<leader>W", "<cmd>wa<cr>", { desc = "Save all files" })

-- Quit
vim.keymap.set("n", "<leader>qq", "<cmd>quit<cr>", { desc = "[Q]uit window" })
vim.keymap.set("n", "<leader>qa", "<cmd>qall<cr>", { desc = "Quit [a]ll" })
vim.keymap.set("n", "<leader>qA", "<cmd>qall!<cr>", { desc = "Quit [a]ll (force)" })

-- <C-l>, the default key for clearing multicursors, is mapped to window navigation.
local multicursor_ns = vim.api.nvim_create_namespace("nvim.multicursor")

-- Clear multicursors, search highlights and close floating windows when pressing <Esc> in normal mode
vim.keymap.set("n", "<Esc>", function()
    -- noice loads on VeryLazy; before that there is nothing to dismiss.
    if package.loaded["noice"] then
        require("noice").cmd("dismiss")
    end
    vim.cmd("nohlsearch")
    vim.api.nvim_buf_clear_namespace(0, multicursor_ns, 0, -1)

    local curr = vim.api.nvim_get_current_win()
    if vim.api.nvim_win_get_config(curr).relative ~= "" then
        vim.api.nvim_win_close(curr, false)
    end
end)
