-- Fuzzy import picker over dependency items, see lua/custom/rust_import.lua.
local function pick(opts)
  return function() require('custom.rust_import').pick(opts) end
end
vim.keymap.set('n', '<leader>si', pick(), { buffer = true, desc = '[S]earch Rust [I]mport' })
vim.keymap.set('i', '<C-g>i', pick(), { buffer = true, desc = 'Search Rust import' })
vim.api.nvim_buf_create_user_command(0, 'RustImport', function(args) pick({ force = args.bang })() end, {
  bang = true,
  desc = 'Fuzzy-import a dependency item (! regenerates the index)',
})
