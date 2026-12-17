import ast
import pathlib
import unittest


BACKEND_ROOT = pathlib.Path(__file__).resolve().parent.parent
STDLIB_MODULES_GUARD = {
    "asyncio",
    "json",
    "logging",
    "hashlib",
    "os",
    "re",
    "sys",
    "time",
    "math",
}


def _iter_backend_py_files():
    for path in BACKEND_ROOT.rglob("*.py"):
        parts = set(path.parts)
        if ".venv" in parts or "__pycache__" in parts:
            continue
        yield path


class TestBackendStaticInvariants(unittest.TestCase):
    def test_all_python_files_parse_without_syntax_errors_or_missing_stdlib_imports(self):
        errors = []
        for path in _iter_backend_py_files():
            source = path.read_text(encoding="utf-8")
            tree = ast.parse(source, filename=str(path))

            bound_names = set()
            seen_top_imports = set()
            for node in tree.body:
                if isinstance(node, ast.Import):
                    for alias in node.names:
                        key = (alias.name, alias.asname)
                        if key in seen_top_imports:
                            errors.append(
                                f"{path.relative_to(BACKEND_ROOT)}:{node.lineno} duplicate import {alias.name}"
                            )
                        seen_top_imports.add(key)
                        bound_names.add(alias.asname or alias.name.split(".")[0])
                elif isinstance(node, ast.ImportFrom):
                    for alias in node.names:
                        bound_names.add(alias.asname or alias.name)
                elif isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
                    bound_names.add(node.name)
                elif isinstance(node, ast.Assign):
                    for target in node.targets:
                        if isinstance(target, ast.Name):
                            bound_names.add(target.id)
                elif isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name):
                    bound_names.add(node.target.id)

            # Check for unimported stdlib module references (e.g. asyncio.gather / json.loads)
            for node in ast.walk(tree):
                if isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name):
                    mod = node.value.id
                    if mod in STDLIB_MODULES_GUARD and mod not in bound_names:
                        # Allow local/function-level imports or parameters
                        local_bound = False
                        for inner in ast.walk(tree):
                            if isinstance(inner, (ast.Import, ast.ImportFrom)):
                                for alias in inner.names:
                                    if (alias.asname or alias.name.split(".")[0]) == mod:
                                        local_bound = True
                                        break
                            elif isinstance(inner, ast.arg) and inner.arg == mod:
                                local_bound = True
                                break
                        if not local_bound:
                            errors.append(
                                f"{path.relative_to(BACKEND_ROOT)}:{node.lineno} uses '{mod}' without importing it"
                            )

        self.assertEqual(errors, [], "\n".join(errors))

    def test_requirements_txt_is_pinned_and_hashed(self):
        req_path = BACKEND_ROOT / "requirements.txt"
        lines = [
            line.strip()
            for line in req_path.read_text(encoding="utf-8").splitlines()
            if line.strip() and not line.strip().startswith("#")
        ]
        self.assertTrue(any("--hash=sha256:" in line for line in lines), "requirements.txt must include --hash=sha256: entries")
        pkg_lines = [line for line in lines if not line.startswith("--hash=")]
        unpinned = [line for line in pkg_lines if "==" not in line]
        self.assertEqual(unpinned, [], f"Unpinned packages in requirements.txt: {unpinned}")


if __name__ == "__main__":
    unittest.main()
