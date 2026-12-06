# glyph.nvim

A Git client for Neovim.

## Installation

Requires Neovim 0.12 and Git on PATH. The Nix package includes the Go backend
and declares [Goda.vim](https://github.com/Shougo/goda.vim) as a dependency.

Without Nix, add Glyph and Goda.vim 0.12 to your runtimepath, run
`go install ./cmd/glyph` from this checkout, and put the resulting binary on PATH.

## Setup

```lua
require("glyph").setup({
  mappings = {
    help = "g?", -- Open the current view's keymaps (the default).
    refresh = "gr",
    close = "Q",
  },
})
```

`setup()` is optional. Call `require("glyph").open()` from a Git worktree.

### Custom mappings

Glyph does not install a global shortcut. To add one:

```lua
vim.keymap.set("n", "<leader>G", function()
  require("glyph").open()
end, { desc = "Open Glyph" })
```

Unspecified actions keep their default keys. Use `false` to disable a binding,
for example `mappings = { stash = false }`. Set `default_mappings = false`
to bind only the actions listed in `mappings`.

See the [action definitions and default keys](lua/glyph/keymaps.lua).
Changes to `setup()` apply when a new Glyph view opens.
