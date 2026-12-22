#ifndef TREE_SITTER_HTML_H
#define TREE_SITTER_HTML_H

typedef struct TSLanguage TSLanguage;

/// The html grammar, vendored by scripts/vendor-tree-sitter-grammars.sh at 73a3947324f6efddf9e17c0ea58d454843590cc0.
const TSLanguage *tree_sitter_html(void);

#endif
