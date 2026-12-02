-- Diffview configuration (Gear 2 of the 3-Gear Terminal PR Stack)
local function resolve_pr_base()
	local origin_head = vim.fn.systemlist("git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null")[1]
	if origin_head and origin_head ~= "" then
		return origin_head:gsub("^refs/remotes/", "")
	end
	for _, candidate in ipairs({ "origin/main", "origin/master", "main", "master" }) do
		vim.fn.system({ "git", "rev-parse", "--verify", "--quiet", candidate })
		if vim.v.shell_error == 0 then
			return candidate
		end
	end
	return "HEAD~1"
end

local function open_pr_diffview()
	local base = resolve_pr_base()
	vim.cmd("DiffviewOpen " .. base .. "...HEAD --imply-local")
end

local function style_diffview_panel()
	local map = {
		DiffviewFilePanelInsertions = "diffAdded",
		DiffviewFilePanelDeletions = "diffRemoved",
		DiffviewStatusAdded = "diffAdded",
		DiffviewStatusUntracked = "diffAdded",
		DiffviewStatusModified = "diffChanged",
		DiffviewStatusRenamed = "diffChanged",
		DiffviewStatusDeleted = "diffRemoved",
	}
	for target, src in pairs(map) do
		local hl = vim.api.nvim_get_hl(0, { name = src, link = false })
		if hl and hl.fg then
			vim.api.nvim_set_hl(0, target, { fg = hl.fg, bold = hl.bold })
		end
	end
end

local function patch_diffview_stat_signs()
	local rc = require("diffview.renderer").RenderComponent
	if not rc or rc._plus_minus_patched then
		return
	end
	local orig = rc.add_text
	rc.add_text = function(self, text, hl_group)
		if type(text) == "string" and text:match("^%s*%d+$") then
			if hl_group == "DiffviewFilePanelInsertions" then
				text = text:gsub("(%d+)", "+%1", 1)
			elseif hl_group == "DiffviewFilePanelDeletions" then
				text = text:gsub("(%d+)", "-%1", 1)
			end
		end
		return orig(self, text, hl_group)
	end
	rc._plus_minus_patched = true
end

return {
	"sindrets/diffview.nvim",
	dependencies = { "nvim-tree/nvim-web-devicons" },
	cmd = {
		"DiffviewOpen",
		"DiffviewClose",
		"DiffviewToggleFiles",
		"DiffviewFocusFiles",
		"DiffviewRefresh",
		"DiffviewFileHistory",
	},
	config = function()
		require("diffview").setup({
			enhanced_diff_hl = true,
			view = {
				default = { layout = "diff2_horizontal" },
				merge_tool = {
					-- Top Left: Ours | Top Right: Theirs | Bottom: Result
					layout = "diff3_mixed",
					disable_diagnostics = true,
				},
			},
		})
		style_diffview_panel()
		patch_diffview_stat_signs()
		vim.api.nvim_create_autocmd("ColorScheme", {
			group = vim.api.nvim_create_augroup("DiffviewPanelHl", { clear = true }),
			callback = style_diffview_panel,
		})
	end,
	keys = {
		{ "<leader>gp", open_pr_diffview, desc = "Git: PR Review Mode (origin/HEAD...HEAD)" },
		{ "<leader>gh", "<cmd>DiffviewFileHistory %<cr>", desc = "Git: Current File History" },
		{ "<leader>gH", "<cmd>DiffviewFileHistory<cr>", desc = "Git: Branch Commit Walkthrough" },
		{ "<leader>gm", "<cmd>DiffviewOpen<cr>", desc = "Git: Open Working Tree / Merge Editor" },
		{ "<leader>gc", "<cmd>DiffviewClose<cr>", desc = "Git: Close Diffview" },
	},
}
