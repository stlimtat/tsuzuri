#ifndef TREE_SITTER_CSS_H
#define TREE_SITTER_CSS_H

typedef struct TSLanguage TSLanguage;

/// The css grammar, vendored by scripts/vendor-tree-sitter-grammars.sh at dda5cfc5722c429eaba1c910ca32c2c0c5bb1a3f.
const TSLanguage *tree_sitter_css(void);

#endif
