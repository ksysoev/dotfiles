-- rubric.nvim renders and edits Markdown, in place of the render-markdown.nvim that the
-- LazyVim lang.markdown extra brings (the extra stays for marksman, linting, formatting and
-- the browser preview). Like duet.nvim, it runs from a checkout at ~/Documents/Dev/rubric.nvim
-- when there is one, else from GitHub (see `dev` in lua/config/lazy.lua).

return {
  { "MeanderingProgrammer/render-markdown.nvim", enabled = false },
  {
    "ksysoev/rubric.nvim",
    dev = true,
    -- It loads its own modules on first use.
    lazy = false,
    opts = {
      preset = "nerd",
    },
    config = function(_, opts)
      require("rubric").setup(opts)
      -- The extra's toggle key, which goes away with render-markdown.nvim. Per buffer.
      Snacks.toggle({
        name = "Render Markdown",
        get = function()
          return require("rubric.attach").is_enabled(vim.api.nvim_get_current_buf())
        end,
        set = function(state)
          vim.cmd.Rubric(state and "enable" or "disable")
        end,
      }):map("<leader>um")
    end,
  },
}
