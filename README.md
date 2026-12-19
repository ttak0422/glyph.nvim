# glyph.nvim

A Git client for Neovim with a Magit-inspired keymap.

## Installation

Requires Neovim 0.12 or later and Git on `PATH`.

- **Nix:** Add the flake's `packages.<system>.glyph` to your Neovim plugins. It includes the Go backend and its [Goda.vim](https://github.com/Shougo/goda.vim) dependency.
- **Without Nix:** Add Glyph and Goda.vim 0.12 to your runtimepath. With Go 1.26 or later, run `go install ./cmd/glyph` from this checkout and make sure the resulting `glyph` binary is on `PATH`.

## Setup

Glyph does not install a global shortcut. To add one:

```lua
vim.keymap.set("n", "<leader>G", function()
  require("glyph").open()
end, { desc = "Open Glyph" })
```

The current view's keymap stays visible in the bottom panel. `g?` focuses
it and `Esc` returns to the main view.

### Commit graph

Open the log with `ll` or choose a branch or file with `lo`. Set `graph.mode`
to choose how new Glyph views draw the graph.

```lua
require("glyph").setup({
  graph = { mode = "auto" },
})
```

- `"auto"` (default) selects Kitty symbols for a single terminal UI with
  `TERM=xterm-kitty` or `TERM=xterm-ghostty`. Other environments use Unicode.
- `"kitty"` selects [Kitty branch symbols](https://github.com/kovidgoyal/kitty/pull/7681)
  regardless of `TERM`. Use this behind a multiplexer or with a compatible font.
  Kitty 0.36+ and Ghostty draw the symbols themselves. Hollow circles mark
  commits, filled circles mark merges, and fading lines indicate more history.
- `"unicode"` keeps the original `*`, `◆` and box-drawing characters. Choose
  this if the terminal shows missing or unrelated symbols.

Glyph checks that each graph cell fits one column and falls back to Unicode
if the Kitty symbols would shift the lanes. Both renderers use `GlyphGraphNode`,
`GlyphGraphMerge`, and `GlyphGraphLane1` through `GlyphGraphLane6`.

### Custom mappings

`setup()` is optional. Override only the keys you want to change:

```lua
require("glyph").setup({
  mappings = {
    refresh = "gr",
    close = "Q",
    stash = false,
  },
})
```

Use `false` to disable a binding or `default_mappings = false` to bind only
the actions listed in `mappings`. Changes apply to newly opened Glyph views.

See the [action definitions and default keys](lua/glyph/keymaps.lua).
