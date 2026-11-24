-- Quartz (tilevm): tree-sitter highlighting, folds and indent from editors/tree-sitter-quartz
vim.bo.commentstring = "-- %s"
vim.bo.comments = ":--"
vim.bo.shiftwidth = 2
vim.bo.expandtab = true
pcall(vim.treesitter.start)
vim.wo[0][0].foldmethod = "expr"
vim.wo[0][0].foldexpr = "v:lua.vim.treesitter.foldexpr()"
vim.wo[0][0].foldlevel = 99
local ok, nts = pcall(require, "nvim-treesitter")
if ok and nts.indentexpr then
  vim.bo.indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"
end
