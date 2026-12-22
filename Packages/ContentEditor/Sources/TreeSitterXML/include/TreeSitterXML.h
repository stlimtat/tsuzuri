#ifndef TREE_SITTER_XML_H
#define TREE_SITTER_XML_H

typedef struct TSLanguage TSLanguage;

/// The xml grammar, vendored by scripts/vendor-tree-sitter-grammars.sh at 5000ae8f22d11fbe93939b05c1e37cf21117162d.
const TSLanguage *tree_sitter_xml(void);

#endif
