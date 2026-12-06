-- Ghostty config: parser, queries, ftdetect, ftplugin (commentstring + TS start).
return {
	"bezhermoso/tree-sitter-ghostty",
	lazy = false,
	build = "make nvim_install",
}
