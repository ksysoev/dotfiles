-- duet.nvim components for LazyVim's lualine: the agent's status (busy, needs you,
-- done, ...) and, in a review's tab, the review's file position and annotation count.
-- Both read package.loaded first, so the statusline never loads duet before it is used.

local function agent_status()
  local duet = package.loaded["duet"]
  if not duet then
    return "", nil
  end
  return duet.status()
end

local function review_status()
  local session = package.loaded["duet.review.session"]
  return session and session.statusline() or ""
end

return {
  {
    "nvim-lualine/lualine.nvim",
    opts = function(_, opts)
      opts.sections = opts.sections or {}
      opts.sections.lualine_c = opts.sections.lualine_c or {}
      opts.sections.lualine_x = opts.sections.lualine_x or {}

      table.insert(opts.sections.lualine_c, { review_status })
      table.insert(opts.sections.lualine_x, 1, {
        function()
          return (agent_status())
        end,
        color = function()
          return select(2, agent_status())
        end,
      })
    end,
  },
}
