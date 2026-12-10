_: {
  programs.nixvim.plugins.auto-save = {
    enable = true;
    settings = {
      enabled = false;
      condition__raw = ''
        function (buf)
          -- use `:lua print(vim.bo.filetype)` to find more filetypes to exclude
          local excluded_filetypes = {
            "gitcommit",
            "NvimTree",
            "Outline",
            "TelescopePrompt",
            "alpha",
            "dashboard",
            "lazygit",
            "neo-tree",
            "oil",
            "prompt",
            "toggleterm",
          }
          if
            vim.tbl_contains(excluded_filetypes, vim.fn.getbufvar(buf, "&filetype"))
            or vim.tbl_contains(excluded_filenames, vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":t"))
          then
            return false
          end
          return true
        end
      '';
    };
  };
}
