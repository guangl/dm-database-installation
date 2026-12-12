"""Bash executable line coverage, based on AST nodes and DEBUG line numbers."""
import sys
from pathlib import Path

from tree_sitter import Language, Parser
import tree_sitter_bash

PARSER = Parser(Language(tree_sitter_bash.language()))
COMMANDS = {
    "command", "test_command", "declaration_command", "unset_command",
    "variable_assignment", "case_statement", "for_statement", "c_style_for_statement",
}


def executable(node):
    if node.type in COMMANDS or (node.type == "compound_statement" and node.text.startswith(b"((")):
        yield node.start_point.row + 1
    for child in node.named_children:
        yield from executable(child)


def report(path, hits):
    source = path.read_bytes()
    root = PARSER.parse(source).root_node
    if root.has_error:
        raise ValueError(f"Cannot parse {path}")
    lines = set(executable(root))
    missed = lines - set(map(int, hits.read_text().splitlines()))
    count = len(lines) - len(missed)
    print(f"{path}: {count}/{len(lines)} ({count / len(lines):.2%})")
    code = source.decode().splitlines()
    for line in sorted(missed):
        print(f"{line:4d} {code[line-1].strip()}")
    return count * 100 >= len(lines) * 95


if __name__ == "__main__":
    results = [report(Path(f"{prefix}-dameng-dm8-standalone-linux.sh"),
                      Path(sys.argv[1]) / f"{prefix}er.hits")
               for prefix in ("install", "uninstall")]
    sys.exit(not all(results))
