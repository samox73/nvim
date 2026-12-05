-- Runs the test under the cursor / in the file / the last test, for any language.
return {
  {
    'vim-test/vim-test',
    keys = {
      { '<leader>Tn', '<CMD>TestNearest<CR>', desc = '[T]est [n]earest' },
      { '<leader>Tf', '<CMD>TestFile<CR>', desc = '[T]est [f]ile' },
      { '<leader>Tl', '<CMD>TestLast<CR>', desc = '[T]est [l]ast' },
    },
    init = function()
      -- Run in a terminal split instead of a blocking `:!`.
      vim.g['test#strategy'] = 'neovim'
    end,
  },
}
