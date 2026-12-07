_: {
  programs.nixvim = {
    plugins = {
      twilight.enable = true;

      zen-mode = {
        enable = true;
        settings.window = {
          width = 0.75;
          options = {
            signcolumn = "no";
            number = false;
            relativenumber = false;
          };
        };
      };
    };

    extraConfigLua = ''
      local zenmode = require("zen-mode")
      vim.keymap.set("n", "<leader>zm", function() zenmode:toggle() end,
        { desc = "[Z]enMode [T]oggle" })
    '';
  };
}
