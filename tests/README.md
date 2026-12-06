# Integration tests

Run `tests/run.sh` with the Go backend on PATH (or set `GLYPH_BINARY`).
Set `GLYPH_GODA_RTP` to the Goda.vim checkout if it is not on the default
runtime path, and `NVIM` to choose a Neovim binary. The runner uses temporary
repositories and clean Neovim instances, and opens Glyph through the public
`require("glyph").open()` entry point rather than relying on any user's mappings.
