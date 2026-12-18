-- Reload matugen on SIGUSR1
vim.api.nvim_create_autocmd('Signal', {
  pattern = 'SIGUSR1',
  callback = function()
    require('matugen').load()
  end,
})

-- Highlight on yank and paste (vim.hl.on_yank deprecated in 0.13)
vim.api.nvim_create_autocmd({ 'TextYankPost', 'TextPutPost' }, {
  callback = function() vim.hl.hl_op() end,
})

-- Auto-resize splits on window resize
vim.api.nvim_create_autocmd('VimResized', {
  callback = function() vim.cmd('wincmd =') end,
})

-- Remove trailing whitespace on save
vim.api.nvim_create_autocmd('BufWritePre', {
  pattern = '*',
  callback = function()
    -- Only touch lines that actually change (no whole-buffer rewrite).
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    for i, line in ipairs(lines) do
      local trimmed = line:gsub('%s+$', '')
      if trimmed ~= line then
        vim.api.nvim_buf_set_lines(0, i - 1, i, false, { trimmed })
      end
    end
  end,
})
