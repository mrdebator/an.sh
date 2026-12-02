-- This file configures nvim-treesitter for advanced syntax highlighting.

local function patch_nvim012_query_predicates()
	if vim.fn.has("nvim-0.12") ~= 1 then
		return
	end

	-- Ensure nvim-treesitter's legacy predicates load first so our { force = true }
	-- overrides stay active on Neovim 0.12+, where query captures are always TSNode[].
	pcall(require, "nvim-treesitter.query_predicates")

	local query = vim.treesitter.query
	local function unwrap(node)
		if type(node) == "table" then
			return node[1]
		end
		return node
	end

	local html_script_types = {
		importmap = "json",
		module = "javascript",
		["application/ecmascript"] = "javascript",
		["text/ecmascript"] = "javascript",
	}
	local info_aliases = {
		ex = "elixir",
		pl = "perl",
		sh = "bash",
		uxn = "uxntal",
		ts = "typescript",
	}

	query.add_directive("set-lang-from-info-string!", function(match, _, bufnr, pred, metadata)
		local node = unwrap(match[pred[2]])
		if not node then
			return
		end
		local alias = vim.treesitter.get_node_text(node, bufnr):lower()
		local ft = vim.filetype.match({ filename = "a." .. alias })
		metadata["injection.language"] = ft or info_aliases[alias] or alias
	end, { force = true })

	query.add_directive("set-lang-from-mimetype!", function(match, _, bufnr, pred, metadata)
		local node = unwrap(match[pred[2]])
		if not node then
			return
		end
		local mime = vim.treesitter.get_node_text(node, bufnr)
		if html_script_types[mime] then
			metadata["injection.language"] = html_script_types[mime]
		else
			local parts = vim.split(mime, "/", {})
			metadata["injection.language"] = parts[#parts]
		end
	end, { force = true })

	query.add_directive("downcase!", function(match, _, bufnr, pred, metadata)
		local id = pred[2]
		local node = unwrap(match[id])
		if not node then
			return
		end
		local text = vim.treesitter.get_node_text(node, bufnr, { metadata = metadata[id] }) or ""
		metadata[id] = metadata[id] or {}
		metadata[id].text = string.lower(text)
	end, { force = true })

	query.add_predicate("nth?", function(match, _, _, pred)
		local node = unwrap(match[pred[2]])
		local n = tonumber(pred[3])
		if node and n and node:parent() and node:parent():named_child_count() > n then
			return node:parent():named_child(n) == node
		end
		return false
	end, { force = true })

	query.add_predicate("kind-eq?", function(match, _, _, pred)
		local node = unwrap(match[pred[2]])
		if not node then
			return true
		end
		local types = { unpack(pred, 3) }
		return vim.tbl_contains(types, node:type())
	end, { force = true })
end

return {
	"nvim-treesitter/nvim-treesitter",
	branch = "master",
	build = ":TSUpdate",
	event = { "BufReadPre", "BufNewFile" },
	opts = {
		ensure_installed = {
			"bash",
			"c",
			"go",
			"javascript",
			"json",
			"lua",
			"markdown",
			"markdown_inline",
			"proto",
			"python",
			"toml",
			"typescript",
			"yaml",
		},
		-- Install parsers synchronously (only applied to `ensure_installed`)
		sync_install = false,
		-- Automatically install missing parsers when entering buffer
		auto_install = true,
		highlight = {
			enable = true,
			additional_vim_regex_highlighting = false,
		},
		indent = {
			enable = true,
		},
	},
	config = function(_, opts)
		require("nvim-treesitter.configs").setup(opts)
		patch_nvim012_query_predicates()
	end,
}
