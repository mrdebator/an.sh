-- Automatic Commands

local augroup = vim.api.nvim_create_augroup
local autocmd = vim.api.nvim_create_autocmd

-- Define the autocommand group
local autosave_group = augroup("AutoSaveGroup", { clear = true })
local uv = vim.uv or vim.loop

local function get_disk_mtime(path)
	if not path or path == "" then
		return nil
	end
	local stat = uv.fs_stat(path)
	if not stat or not stat.mtime then
		return nil
	end
	return stat.mtime.sec * 1e9 + (stat.mtime.nsec or 0)
end

-- Record disk mtime whenever a buffer is read or written so autosave never
-- silently clobbers edits made externally by a CLI coding agent.
autocmd({ "BufReadPost", "BufWritePost" }, {
	group = autosave_group,
	pattern = "*",
	callback = function(args)
		local path = vim.api.nvim_buf_get_name(args.buf)
		vim.b[args.buf].spidey_disk_mtime = get_disk_mtime(path)
	end,
})

-- Auto-reload buffers modified externally by adjacent agent panes
autocmd({ "FocusGained", "BufEnter", "CursorHold", "CursorHoldI" }, {
	group = augroup("AgentAutoReload", { clear = true }),
	pattern = "*",
	callback = function()
		if vim.fn.mode() ~= "c" and vim.bo.buftype == "" then
			vim.cmd("silent! checktime")
		end
	end,
})

-- The autosave logic (guarded against external agent edits)
local autosave = function(args)
	local bufnr = args.buf
	if not vim.bo[bufnr].modified or vim.bo[bufnr].readonly or vim.bo[bufnr].buftype ~= "" then
		return
	end
	local path = vim.api.nvim_buf_get_name(bufnr)
	if path == "" then
		return
	end

	local recorded = vim.b[bufnr].spidey_disk_mtime
	local current = get_disk_mtime(path)
	if recorded and current and current > recorded then
		vim.notify(
			"Skipped autosave: '" .. vim.fn.fnamemodify(path, ":t") .. "' changed on disk (external edit)",
			vim.log.levels.WARN
		)
		vim.cmd("silent! checktime")
		return
	end

	vim.cmd("silent! write")
	vim.b[bufnr].spidey_disk_mtime = get_disk_mtime(path)
end

-- Create the autocommands
autocmd({
	-- Events that trigger a save
	"BufLeave", -- When you leave a buffer (switch files)
	"FocusLost", -- When you leave NeoVim (switch panes/applications)
}, {
	group = autosave_group,
	pattern = "*", -- Apply to all file types
	callback = autosave,
})

autocmd("VimEnter", {
	group = augroup("dashboard", { clear = true }),
	callback = function()
		-- Only show if no files were opened and we're not in a special mode
		if vim.fn.argc() == 0 and vim.fn.line2byte("$") == -1 then
			-- Small delay to ensure everything is loaded
			vim.defer_fn(function()
				require("core.dashboard").show_dashboard()
			end, 10)
		end
	end,
})

-- Highlight yanked text briefly
autocmd("TextYankPost", {
	group = augroup("highlight_yank", { clear = true }),
	callback = function()
		vim.highlight.on_yank({ timeout = 200 })
	end,
})

-- Remove trailing whitespace on save
autocmd("BufWritePre", {
	group = augroup("trim_whitespace", { clear = true }),
	pattern = "*",
	callback = function()
		local save_cursor = vim.fn.getpos(".")
		vim.cmd([[%s/\s\+$//e]])
		vim.fn.setpos(".", save_cursor)
	end,
})

-- Manual command to show dashboard
vim.keymap.set("n", "<leader>sd", function()
	require("core.dashboard").show_dashboard()
end, { desc = "Security Dashboard" })

-- :S command for project-wide substitution on the quickfix list.
-- Usage: :S/find_this/replace_with_this/g
vim.api.nvim_create_user_command("S", function(opts)
	-- Get the search/replace pattern from the command arguments
	local pattern = table.concat(opts.fargs, " ")
	if pattern == "" then
		print("Error: No substitution pattern provided.")
		return
	end

	-- Run the substitution on every item in the quickfix list
	vim.cmd("cfdo %s/" .. pattern .. "| update")
end, {
	nargs = "*", -- This command takes any number of arguments
	complete = "command",
})
