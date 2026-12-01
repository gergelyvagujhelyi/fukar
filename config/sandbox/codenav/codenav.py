#!/usr/bin/env python3
"""Code navigation for pi in the sandbox: read one function instead of a whole file.

    codenav.py outline <file>          functions/classes of a file, with line ranges
    codenav.py show <name> [<path>]    the source of a function/class by name (Class.method works)
    codenav.py callers <name> [<path>] where a name is used, with the enclosing function
    codenav.py map [dotnet|frontend|auto] [overview.md]
                                       the repo map (Markdown) given to pi at the start

Python files are parsed with ast (exact). Kotlin, C# and TypeScript/JavaScript files with a small scanner that
skips strings and comments and matches braces (good enough for ordinary code; it never
runs code). Run from the repo root (/work in the sandbox). Read-only.
A profile can make its own map instead: profiles/<name>/map.py, which imports this module
(run.sh puts /opt/codenav on its path) and prints the map.
"""

import ast
import os
import re
import subprocess
import sys

ROOT = os.getcwd()
SKIP_DIRS = {".git", "build", ".gradle", "node_modules", "__pycache__", ".ruff_cache", ".pytest_cache", "migrations",
             "bin", "obj", "TestResults", "dist", "coverage", "storybook-static"}
TS_EXTS = (".ts", ".tsx", ".mts", ".cts", ".js", ".jsx", ".mjs", ".cjs")
SOURCE_EXTS = (".py", ".kt", ".cs") + TS_EXTS
MAX_SHOW_LINES = 250
MAX_CALLERS = 60


class Sym:
    __slots__ = ("kind", "name", "qual", "start", "end", "depth", "sig")

    def __init__(self, kind, name, qual, start, end, depth, sig):
        self.kind, self.name, self.qual, self.start, self.end, self.depth, self.sig = kind, name, qual, start, end, depth, sig


# ---------- Python ----------

def py_symbols(path, text):
    try:
        tree = ast.parse(text)
    except SyntaxError:
        return []
    out = []
    lines = text.splitlines()

    def walk(node, prefix, depth):
        for child in ast.iter_child_nodes(node):
            if isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
                kind = "class" if isinstance(child, ast.ClassDef) else ("async def" if isinstance(child, ast.AsyncFunctionDef) else "def")
                start = min([d.lineno for d in child.decorator_list] + [child.lineno])
                qual = f"{prefix}.{child.name}" if prefix else child.name
                sig = lines[child.lineno - 1].strip()
                out.append(Sym(kind, child.name, qual, start, child.end_lineno, depth, sig))
                if depth < 2:
                    walk(child, qual, depth + 1)

    walk(tree, "", 0)
    return out


def py_docline(text):
    try:
        doc = ast.get_docstring(ast.parse(text)) or ""
    except SyntaxError:
        return ""
    return doc.strip().splitlines()[0] if doc.strip() else ""


# ---------- Kotlin ----------

KT_DECL = re.compile(
    r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*"
    r"(?:(?:private|internal|public|protected|override|suspend|inline|operator|data|sealed|enum|abstract|open|inner|"
    r"companion|value|annotation|tailrec|external|infix|const|lateinit|actual|expect|noinline|crossinline)\s+)*"
    r"(fun\s+interface|fun|class|object|interface|val|var)\b\s*"
    r"(?:<[^>]*>\s*)?(?:[\w.<>?, ]+\.)?([A-Za-z_][\w]*|`[^`]+`)?"
)


def kt_code_mask(text):
    """Per character: True where it's code (not in a string or comment)."""
    n = len(text)
    mask = [True] * n
    i = 0
    while i < n:
        c = text[i]
        if text.startswith("//", i):
            j = text.find("\n", i)
            j = n if j < 0 else j
            for k in range(i, j):
                mask[k] = False
            i = j
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            j = n if j < 0 else j + 2
            for k in range(i, j):
                mask[k] = False
            i = j
        elif text.startswith('"""', i):
            j = text.find('"""', i + 3)
            j = n if j < 0 else j + 3
            for k in range(i, j):
                mask[k] = False
            i = j
        elif c == '"' or c == "'":
            j = i + 1
            while j < n and text[j] != c and text[j] != "\n":
                j += 2 if text[j] == "\\" else 1
            j = min(j + 1, n)
            for k in range(i, j):
                mask[k] = False
            i = j
        else:
            i += 1
    return mask


def kt_symbols(path, text):
    lines = text.splitlines(keepends=True)
    offsets = []
    pos = 0
    for ln in lines:
        offsets.append(pos)
        pos += len(ln)
    mask = kt_code_mask(text)
    # brace depth at the start of each line
    depth_at = []
    depth = 0
    li = 0
    for idx, ch in enumerate(text):
        while li < len(offsets) and offsets[li] == idx:
            depth_at.append(depth)
            li += 1
        if mask[idx]:
            if ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
    while len(depth_at) < len(lines):
        depth_at.append(depth)

    def line_of(off):
        lo, hi = 0, len(offsets) - 1
        while lo < hi:
            mid = (lo + hi + 1) // 2
            if offsets[mid] <= off:
                lo = mid
            else:
                hi = mid - 1
        return lo

    out = []
    stack = []  # (qualname, end_line, depth, kind)
    for i, ln in enumerate(lines):
        start_off = offsets[i]
        first_code = next((k for k in range(start_off, start_off + len(ln)) if mask[k] and not text[k].isspace()), None)
        if first_code is None:
            continue
        m = KT_DECL.match(ln)
        if not m or not m.group(2):
            continue
        kind = m.group(1).replace("fun interface", "interface")
        name = m.group(2)
        d = depth_at[i]
        if kind in ("val", "var") and d > 1:
            continue  # locals
        # find the body: first '{' or '=' at paren depth 0 after the name, on code chars
        k = start_off + m.end()
        paren = 0
        end_line = i
        body_found = False
        while k < len(text):
            if mask[k]:
                ch = text[k]
                if ch in "([":
                    paren += 1
                elif ch in ")]":
                    paren -= 1
                elif paren == 0 and ch == "{":
                    bd = 0
                    j = k
                    while j < len(text):
                        if mask[j]:
                            if text[j] == "{":
                                bd += 1
                            elif text[j] == "}":
                                bd -= 1
                                if bd == 0:
                                    break
                        j += 1
                    end_line = line_of(min(j, len(text) - 1))
                    body_found = True
                    break
                elif paren == 0 and ch == "=" and text[k + 1:k + 2] != "=" and text[k - 1:k] not in "!<>=":
                    # expression body: runs until a line back at this indentation (or less)
                    base = len(ln) - len(ln.lstrip())
                    j = i + 1
                    while j < len(lines):
                        s = lines[j]
                        if s.strip() and (len(s) - len(s.lstrip())) <= base and not s.lstrip().startswith((".", "?", ":", "+", "-", "*", "&&", "||", ")", "]", "}")):
                            break
                        j += 1
                    end_line = max(i, j - 1)
                    while end_line > i and not lines[end_line].strip():
                        end_line -= 1
                    body_found = True
                    break
                elif paren == 0 and ch == "\n" and kind in ("val", "var", "class", "object", "interface"):
                    nxt = text[k + 1:k + 200].lstrip()
                    if not nxt.startswith(("{", "=", ":", ".", "by ", "where", "get(", "set(")):
                        break
                elif paren == 0 and ch == "\n" and kind == "fun":
                    nxt = text[k + 1:k + 200].lstrip()
                    if not nxt.startswith(("{", "=", ":", ".", "where", ")")) and paren == 0 and text[k - 1:k] not in ",(":
                        break
            k += 1
        if not body_found:
            end_line = line_of(k if k < len(text) else len(text) - 1)
        # Close what ended before this line (end lines come from brace matching, so
        # constructor parameters at the class's own brace depth don't close it).
        while stack and stack[-1][1] < i:
            stack.pop()
        if kind in ("val", "var") and stack and stack[-1][3] == "fun":
            continue  # a local inside a function body
        prefix = stack[-1][0] if stack else ""
        qual = f"{prefix}.{name}" if prefix else name
        sig = ln.strip()
        if len(sig) > 160:
            sig = sig[:160] + " …"
        out.append(Sym(kind, name, qual, i + 1, end_line + 1, len(stack), sig))
        if kind in ("class", "object", "interface") or (kind == "fun" and body_found):
            stack.append((qual, end_line, d, kind))
    return out


def kt_docline(text):
    m = re.search(r"/\*\*(.*?)\*/", text, re.S)
    if not m:
        return ""
    for raw in m.group(1).splitlines():
        s = raw.strip().lstrip("*").strip()
        if s and not s.startswith("@"):
            return s
    return ""


# ---------- C# ----------

CS_TYPE_KINDS = ("class", "struct", "interface", "enum", "record")
CS_MODS = (r"(?:(?:public|private|protected|internal|static|virtual|override|abstract|sealed|async|extern|unsafe|"
           r"new|partial|readonly|ref|required|file|implicit|explicit|operator)\s+)*")
CS_ATTRS = r"(?:\[[^\[\]]*(?:\[[^\[\]]*\][^\[\]]*)*\]\s*)*"
CS_TYPE = re.compile(r"^\s*" + CS_ATTRS + CS_MODS + r"(class|struct|interface|enum|record(?:\s+class|\s+struct)?)\s+([A-Za-z_]\w*)")
# A type reference: Foo, Foo.Bar<T, List<U>>[], int?, (int a, string b)
CS_TYPEREF = r"(?:(?:[A-Za-z_][\w.:]*(?:<[^;{}()=]*?>)?|\([^()]*\))(?:\[[,\s]*\])*\??)"
CS_METHOD = re.compile(r"^\s*" + CS_ATTRS + CS_MODS + r"(?P<ret>" + CS_TYPEREF + r"\s+)?"
                       r"(?:[A-Za-z_][\w.]*\.)?(?P<name>~?[A-Za-z_]\w*)\s*(?:<[^()]*?>)?\s*\(")
CS_NOT_NAMES = {"if", "while", "for", "foreach", "switch", "catch", "using", "lock", "return", "new", "nameof",
                "typeof", "sizeof", "default", "checked", "unchecked", "fixed", "base", "this", "when", "await",
                "throw", "yield", "else", "do", "try", "finally", "get", "set", "init", "add", "remove", "where"}


def cs_code_mask(text):
    """Per character: True where it's code (not in a string, char or comment)."""
    n = len(text)
    mask = [True] * n
    i = 0

    def blank(a, b):
        for k in range(a, b):
            mask[k] = False

    while i < n:
        c = text[i]
        if text.startswith("//", i):
            j = text.find("\n", i)
            j = n if j < 0 else j
            blank(i, j)
            i = j
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            j = n if j < 0 else j + 2
            blank(i, j)
            i = j
        elif c == '"':
            start = i
            while start > 0 and text[start - 1] in "$@":  # $"..", @"..", $@"..", $$"""..
                start -= 1
            q = 0
            while i + q < n and text[i + q] == '"':
                q += 1
            if q >= 3:  # raw string: ends at the same run of quotes
                j = text.find('"' * q, i + q)
                j = n if j < 0 else j + q
            elif "@" in text[start:i]:  # verbatim: "" is a quote, may span lines
                j = i + 1
                while j < n:
                    if text[j] == '"':
                        if text[j + 1:j + 2] == '"':
                            j += 2
                            continue
                        break
                    j += 1
                j = min(j + 1, n)
            elif q == 2:  # empty string ""
                j = i + 2
            else:
                j = i + 1
                while j < n and text[j] != '"' and text[j] != "\n":
                    j += 2 if text[j] == "\\" else 1
                j = min(j + 1, n)
            blank(start, j)
            i = j
        elif c == "'":
            j = i + 1
            while j < n and text[j] != "'" and text[j] != "\n" and j - i < 12:
                j += 2 if text[j] == "\\" else 1
            if j < n and text[j] == "'":
                blank(i, j + 1)
                i = j + 1
            else:
                i += 1
        else:
            i += 1
    return mask


def cs_symbols(path, text):
    lines = text.splitlines(keepends=True)
    offsets = []
    pos = 0
    for ln in lines:
        offsets.append(pos)
        pos += len(ln)
    mask = cs_code_mask(text)
    n = len(text)
    depth_before = [0] * (n + 1)  # brace depth before each character
    d = 0
    for idx, ch in enumerate(text):
        depth_before[idx] = d
        if mask[idx]:
            if ch == "{":
                d += 1
            elif ch == "}":
                d -= 1
    depth_before[n] = d

    def line_of(off):
        lo, hi = 0, len(offsets) - 1
        while lo < hi:
            mid = (lo + hi + 1) // 2
            if offsets[mid] <= off:
                lo = mid
            else:
                hi = mid - 1
        return lo

    def match_brace(k):
        bd = 0
        j = k
        while j < n:
            if mask[j]:
                if text[j] == "{":
                    bd += 1
                elif text[j] == "}":
                    bd -= 1
                    if bd == 0:
                        return j
            j += 1
        return n - 1

    def body_end(k, is_type):
        """From just after the name: (end offset, offset of the body's '{' or None)."""
        paren = 0
        while k < n:
            if mask[k]:
                ch = text[k]
                if ch in "([":
                    paren += 1
                elif ch in ")]":
                    paren -= 1
                elif paren == 0 and ch == "{":
                    return match_brace(k), k
                elif paren == 0 and ch == ";":
                    return k, None
                elif paren == 0 and ch == "=" and text[k + 1:k + 2] == ">" and not is_type:
                    j = k + 2
                    p = 0
                    while j < n:
                        if mask[j]:
                            if text[j] in "([{":
                                p += 1
                            elif text[j] in ")]}":
                                p -= 1
                            elif text[j] == ";" and p <= 0:
                                break
                        j += 1
                    return min(j, n - 1), None
                elif paren == 0 and ch == "=" and not is_type:
                    return k, None  # a field or property initialiser, not a method
            k += 1
        return n - 1, None

    def attr_start(i):
        """Include the attribute lines ([HttpGet], [Fact]) right above a declaration."""
        j = i
        while j > 0:
            s = lines[j - 1].strip()
            if s.startswith("[") and s.endswith("]"):
                j -= 1
            else:
                break
        return j

    out = []
    stack = []  # (qual, end_line, body_depth, kind, name)
    skip_until = -1  # last line of the member found last (its body and continuation lines)
    for i, ln in enumerate(lines):
        start_off = offsets[i]
        first = next((k for k in range(start_off, start_off + len(ln)) if not text[k].isspace()), None)
        if first is None or not mask[first] or text[first] == "#" or i <= skip_until:
            continue
        while stack and stack[-1][1] < i:
            stack.pop()
        d = depth_before[first]
        in_type_body = bool(stack) and stack[-1][3] in CS_TYPE_KINDS and d == stack[-1][2]
        if stack and not in_type_body:
            continue  # inside a method body, or a type's nested braces
        m = CS_TYPE.match(ln)
        if m:
            kind = m.group(1).split()[0]
            name = m.group(2)
            end, brace = body_end(start_off + m.end(), True)
            end_line = line_of(end)
            prefix = stack[-1][0] if stack else ""
            qual = f"{prefix}.{name}" if prefix else name
            sig = ln.strip()
            out.append(Sym(kind, name, qual, attr_start(i) + 1, end_line + 1, len(stack), sig[:160] + (" …" if len(sig) > 160 else "")))
            if brace is not None:
                stack.append((qual, end_line, depth_before[brace] + 1, kind, name))
            continue
        if not in_type_body:
            continue  # top-level statements or a namespace: only types count there
        m = CS_METHOD.match(ln)
        if not m:
            continue
        name = m.group("name")
        owner = stack[-1][4]
        is_ctor = name.lstrip("~") == owner
        if name in CS_NOT_NAMES or not (m.group("ret") or is_ctor):
            continue  # only constructors come without a return type: this is a call
        end, _ = body_end(start_off + m.end() - 1, False)
        if text[end:end + 1] == "=" and text[end + 1:end + 2] != ">":
            continue
        end_line = line_of(end)
        skip_until = end_line
        kind = "ctor" if is_ctor else "method"
        qual = f"{stack[-1][0]}.{name}"
        sig = ln.strip()
        out.append(Sym(kind, name, qual, attr_start(i) + 1, end_line + 1, len(stack), sig[:160] + (" …" if len(sig) > 160 else "")))
    return out


def cs_attrs_above(lines, decl_line):
    """The attribute text on the lines right above a declaration (1-based line), plus its own line."""
    out = []
    j = decl_line - 1
    while j > 0:
        s = lines[j - 1].strip()
        if s.startswith("[") and s.endswith("]"):
            out.append(s)
            j -= 1
        else:
            break
    return " ".join(reversed(out))


# ---------- TypeScript / JavaScript ----------

TS_ID = r"[A-Za-z_$][\w$]*"
TS_PREFIX = r"^\s*(?:export\s+)?(?:default\s+)?(?:declare\s+)?"
TS_FUNC = re.compile(TS_PREFIX + r"(?:async\s+)?function\s*\*?\s*(" + TS_ID + r")")
TS_CLASS = re.compile(TS_PREFIX + r"(?:abstract\s+)?class\s+(" + TS_ID + r")")
TS_IFACE = re.compile(TS_PREFIX + r"interface\s+(" + TS_ID + r")")
TS_TYPE = re.compile(TS_PREFIX + r"type\s+(" + TS_ID + r")\s*(?:<[^=]*>)?\s*=")
TS_ENUM = re.compile(TS_PREFIX + r"(?:const\s+)?enum\s+(" + TS_ID + r")")
TS_CONST = re.compile(TS_PREFIX + r"(?:const|let|var)\s+(" + TS_ID + r")\s*(?::[^=]+?)?=(?!=)\s*")
TS_MEMBER_MODS = r"(?:(?:public|private|protected|static|readonly|abstract|override|async|declare|get|set|accessor)\s+)*"
TS_METHOD = re.compile(r"^\s*(?:@" + TS_ID + r"(?:\([^)]*\))?\s+)*" + TS_MEMBER_MODS + r"\*?\s*(#?" + TS_ID + r")\s*\??\s*(?:<[^()]*>)?\s*\(")
TS_FIELD_FN = re.compile(r"^\s*" + TS_MEMBER_MODS + r"(#?" + TS_ID + r")\s*(?::[^=]+?)?=(?!=)\s*(?=(?:async\s*)?(?:\(|<|function\b|" + TS_ID + r"\s*=>))")
TS_TEST = re.compile(r"^\s*(describe|it|test|suite)(?:\.(?:only|skip|concurrent|todo|fails|sequential))*\s*\(\s*(['\"`])(.+?)\2")
TS_FN_VALUE = re.compile(r"(?:async\s*)?(?:\(|function\b|<[\w\s,=]*>\s*\(|" + TS_ID + r"\s*=>)|(?:React\.)?(?:memo|forwardRef|useCallback|useMemo)\s*[<(]")
TS_NOT_NAMES = {"if", "for", "while", "switch", "catch", "function", "return", "with", "await", "typeof", "new",
                "super", "import", "export", "else", "do", "try", "yield", "delete", "void", "throw"}
TS_REGEX_PREV = set("(,=:[!&|?{};+-*%~^")
TS_REGEX_WORDS = {"return", "typeof", "case", "in", "of", "void", "yield", "await", "delete", "throw", "else", "do"}


def ts_code_mask(text):
    """Per character: True where it's code (not in a string, template, regex literal or comment)."""
    n = len(text)
    mask = [True] * n

    def quote_end(i):
        q = text[i]
        j = i + 1
        while j < n and text[j] != q and text[j] != "\n":
            j += 2 if text[j] == "\\" else 1
        return min(j + 1, n)

    def tmpl_end(i):  # i at the opening backtick; ${...} may hold strings and templates
        j = i + 1
        while j < n:
            ch = text[j]
            if ch == "\\":
                j += 2
            elif ch == "`":
                return j + 1
            elif ch == "$" and text[j + 1:j + 2] == "{":
                j = expr_end(j + 2)
            else:
                j += 1
        return n

    def expr_end(j):
        depth = 1
        while j < n:
            ch = text[j]
            if ch in "'\"":
                j = quote_end(j)
                continue
            if ch == "`":
                j = tmpl_end(j)
                continue
            if ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    return j + 1
            j += 1
        return n

    def prev_code(i):
        """The previous code character and the word ending there (looks back at most 200 chars)."""
        j = i - 1
        while j >= 0 and i - j < 200 and (text[j].isspace() or not mask[j]):
            j -= 1
        if j < 0 or i - j >= 200:
            return "", ""
        k = j
        while k >= 0 and (text[k].isalnum() or text[k] in "_$"):
            k -= 1
        return text[j], text[k + 1:j + 1]

    i = 0
    while i < n:
        c = text[i]
        if text.startswith("//", i):
            j = text.find("\n", i)
            j = n if j < 0 else j
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            j = n if j < 0 else j + 2
        elif c in "'\"":
            j = quote_end(i)
        elif c == "`":
            j = tmpl_end(i)
        elif c == "/":
            pc, pw = prev_code(i)
            j = i + 1
            if pc == "" or pc in TS_REGEX_PREV or pw in TS_REGEX_WORDS:
                in_class = False
                while j < n and text[j] != "\n":
                    if text[j] == "\\":
                        j += 2
                        continue
                    if text[j] == "[":
                        in_class = True
                    elif text[j] == "]":
                        in_class = False
                    elif text[j] == "/" and not in_class:
                        break
                    j += 1
                if j < n and text[j] == "/":
                    j += 1
                    while j < n and text[j].isalpha():
                        j += 1
                else:
                    i += 1
                    continue
            else:
                i += 1
                continue
        else:
            i += 1
            continue
        for k in range(i, min(j, n)):
            mask[k] = False
        i = j
    return mask


def ts_symbols(path, text):
    lines = text.splitlines(keepends=True)
    offsets = []
    pos = 0
    for ln in lines:
        offsets.append(pos)
        pos += len(ln)
    mask = ts_code_mask(text)
    n = len(text)
    depth_before = [0] * (n + 1)
    d = 0
    for idx, ch in enumerate(text):
        depth_before[idx] = d
        if mask[idx]:
            if ch == "{":
                d += 1
            elif ch == "}":
                d -= 1
    depth_before[n] = d

    def line_of(off):
        lo, hi = 0, len(offsets) - 1
        while lo < hi:
            mid = (lo + hi + 1) // 2
            if offsets[mid] <= off:
                lo = mid
            else:
                hi = mid - 1
        return lo

    def match(k, open_ch, close_ch):
        bd = 0
        j = k
        while j < n:
            if mask[j]:
                if text[j] == open_ch:
                    bd += 1
                elif text[j] == close_ch:
                    bd -= 1
                    if bd == 0:
                        return j
            j += 1
        return n - 1

    def next_code(k):
        while k < n and (text[k].isspace() or not mask[k]):
            k += 1
        return k

    def block_end(k):
        """Function/class/interface: (end, body '{' or None) from just after the name."""
        paren = 0
        seen_params = False  # the parameter list has closed
        in_rtype = False     # a `: ReturnType` follows it (may hold `{ ... }` itself)
        while k < n:
            if mask[k]:
                ch = text[k]
                if ch in "([":
                    paren += 1
                elif ch in ")]":
                    paren -= 1
                    if paren == 0 and ch == ")":
                        seen_params = True
                elif paren == 0 and ch == ":" and seen_params:
                    in_rtype = True
                elif paren == 0 and ch == "{":
                    e = match(k, "{", "}")
                    if in_rtype:
                        nk = next_code(e + 1)
                        if nk < n and text[nk] == "{":
                            return match(nk, "{", "}"), nk
                        if nk < n and text[nk] in "|&[<>,":
                            k = e + 1  # still the return type: `{ a: 1 } | null {`
                            continue
                    return e, k
                elif paren == 0 and ch == ";":
                    return k, None
                elif paren == 0 and ch == "\n" and seen_params:
                    prev = k - 1
                    while prev > 0 and text[prev] in " \t\r":
                        prev -= 1
                    nk = next_code(k)
                    if text[prev] not in ",(:|&=<" and text[prev - 1:prev + 1] != "=>" \
                            and (nk >= n or text[nk] not in "{:|&.,<>="):
                        return prev, None  # an overload or abstract signature: no body
            k += 1
        return n - 1, None

    def stmt_end(k):
        """A const or type statement: to the ';' or the line end where nothing continues."""
        depth = 0
        while k < n:
            if mask[k]:
                ch = text[k]
                if ch in "([{":
                    depth += 1
                elif ch in ")]}":
                    depth -= 1
                    if depth < 0:
                        return k - 1
                elif depth == 0 and ch == ";":
                    return k
                elif depth == 0 and ch == "\n":
                    prev = k - 1
                    while prev > 0 and text[prev] in " \t\r":
                        prev -= 1
                    if text[prev] in "=|&,(<?:+-*/.[{" or text[prev - 1:prev + 1] == "=>":
                        k += 1
                        continue
                    nk = next_code(k)
                    if nk < n and (text[nk] in ".?:|&)]}>+-*/,=" or text.startswith(("as ", "satisfies "), nk)):
                        k += 1
                        continue
                    return prev
            k += 1
        return n - 1

    def first_brace(a, b):
        for k in range(a, min(b + 1, n)):
            if mask[k] and text[k] == "{":
                return k
        return None

    out = []
    stack = []  # (qual, end_line, body_depth, kind)
    skip_until = -1
    FN_KINDS = ("function", "method", "const")
    for i, ln in enumerate(lines):
        so = offsets[i]
        first = next((k for k in range(so, so + len(ln)) if not text[k].isspace()), None)
        if first is None or not mask[first] or i <= skip_until:
            continue
        while stack and stack[-1][1] < i:
            stack.pop()
        dd = depth_before[first]
        top = stack[-1] if stack else None
        if top is not None and dd != top[2]:
            continue  # deeper than a direct child of the innermost symbol
        if top is None and dd != 0:
            continue
        parent_kind = top[3] if top else "module"
        found = None  # (kind, name, end, body_brace, head_end)
        if parent_kind in ("module", "describe", "function", "method", "const", "test"):
            m = TS_TEST.match(ln)
            if m and (parent_kind in ("module", "describe") or m.group(1) == "describe"):
                po = text.find("(", so + m.start(1))
                e = match(po, "(", ")")
                kind = "describe" if m.group(1) in ("describe", "suite") else "test"
                found = (kind, m.group(3), e, first_brace(po, e), po)
        if found is None and parent_kind in ("module", "describe", "function", "method", "const", "test"):
            m = TS_FUNC.match(ln)
            if m:
                e, b = block_end(so + m.end())
                found = ("function", m.group(1), e, b, b if b is not None else e)
            else:
                m = TS_CONST.match(ln)
                if m:
                    is_fn = bool(TS_FN_VALUE.match(text, so + m.end()))
                    if parent_kind == "module" or is_fn:
                        e = stmt_end(so + m.end())
                        b = first_brace(so + m.end(), e) if is_fn else None
                        found = ("const", m.group(1), e, b, b if b is not None else e)
        if found is None and parent_kind == "module":
            for rx, kind in ((TS_CLASS, "class"), (TS_IFACE, "interface"), (TS_ENUM, "enum")):
                m = rx.match(ln)
                if m:
                    e, b = block_end(so + m.end())
                    found = (kind, m.group(1), e, b, b if b is not None else e)
                    break
            if found is None:
                m = TS_TYPE.match(ln)
                if m:
                    e = stmt_end(so + m.end())
                    found = ("type", m.group(1), e, None, e)
        if found is None and parent_kind == "class":
            m = TS_FIELD_FN.match(ln)
            if m:
                e = stmt_end(so + m.end())
                b = first_brace(so + m.end(), e)
                found = ("method", m.group(1), e, b, b if b is not None else e)
            else:
                m = TS_METHOD.match(ln)
                if m and m.group(1) not in TS_NOT_NAMES:
                    e, b = block_end(so + m.end() - 1)
                    found = ("method", m.group(1), e, b, b if b is not None else e)
        if found is None:
            continue
        kind, name, e, b, head_end = found
        end_line = line_of(e)
        prefix = top[0] if top else ""
        qual = f"{prefix}.{name}" if prefix else name
        start = i
        while start > 0 and lines[start - 1].strip().startswith("@"):  # decorators
            start -= 1
        sig = ln.strip()
        out.append(Sym(kind, name, qual, start + 1, end_line + 1, len(stack), sig[:160] + (" …" if len(sig) > 160 else "")))
        if b is not None and kind in FN_KINDS + ("class", "describe", "test"):
            stack.append((qual, end_line, depth_before[b] + 1, kind))
            skip_until = line_of(b)
        else:
            skip_until = end_line
    return out


# ---------- shared ----------

def source_files(base=".", exts=SOURCE_EXTS):
    if os.path.isfile(base):  # a single file as the search path
        if base.endswith(exts):
            yield os.path.normpath(base)
        return
    for dirpath, dirnames, filenames in os.walk(base):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS and not d.startswith("."))
        for f in sorted(filenames):
            if f.endswith(exts):
                yield os.path.normpath(os.path.join(dirpath, f))


def symbols_of(path):
    try:
        text = open(path, encoding="utf-8", errors="replace").read()
    except OSError:
        return []
    if path.endswith(".py"):
        return py_symbols(path, text)
    if path.endswith(".kt"):
        return kt_symbols(path, text)
    if path.endswith(".cs"):
        return cs_symbols(path, text)
    if path.endswith(TS_EXTS):
        return ts_symbols(path, text)
    return []


def rel(path):
    return os.path.relpath(path, ROOT)


def cmd_outline(path):
    if not os.path.isfile(path):
        return f"No such file: {path}"
    syms = symbols_of(path)
    if not syms:
        return f"{rel(path)}: no functions or classes found (or not a .py/.kt/.cs/.ts/.tsx/.js/.jsx file)."
    total = sum(1 for _ in open(path, encoding="utf-8", errors="replace"))
    out = [f"{rel(path)} ({total} lines). Read one item with show(name) or read(path, offset, limit)."]
    for s in syms:
        if s.kind in ("val", "var") and s.depth > 0:
            continue
        out.append(f"{'  ' * s.depth}L{s.start}-{s.end}  {s.kind} {s.qual}   | {s.sig[:120]}")
    return "\n".join(out)


def find_defs(name, base):
    want = name.split(".")
    hits = []
    for f in source_files(base):
        for s in symbols_of(f):
            q = s.qual.split(".")
            if q[-len(want):] == want:
                hits.append((f, s))
    return hits


def cmd_show(name, base):
    hits = find_defs(name, base)
    if not hits:
        return f"No function or class named {name!r} found" + (f" under {base}" if base != "." else "") + ". Try search, or outline on the file."
    hits.sort(key=lambda h: (h[1].kind in ("val", "var"), h[0]))
    out = []
    if len(hits) > 3:
        out.append(f"{len(hits)} definitions of {name!r}; showing the first 3. Others:")
        for f, s in hits[3:20]:
            out.append(f"  {rel(f)}:{s.start}-{s.end}  {s.kind} {s.qual}")
        out.append("Narrow with path=<file> or Class.method.\n")
    for f, s in hits[:3]:
        lines = open(f, encoding="utf-8", errors="replace").read().splitlines()
        end = min(s.end, s.start + MAX_SHOW_LINES - 1)
        out.append(f"== {rel(f)}:{s.start}-{s.end}  {s.kind} {s.qual}")
        for n in range(s.start, end + 1):
            out.append(f"{n:5d}  {lines[n - 1]}")
        if end < s.end:
            out.append(f"   … {s.end - end} more lines (read {rel(f)} with offset {end + 1})")
        out.append("")
    return "\n".join(out).rstrip()


def is_test_path(path):
    if "/test" in path or "tests/" in path or "__tests__" in path or re.search(r"\.(test|spec)\.[cm]?[jt]sx?$", path):
        return True
    return any(re.search(r"(?i)(^tests?$|\.tests?$|tests$)", part) for part in path.split("/")[:-1])


def cmd_callers(name, base):
    word = name.split(".")[-1]
    try:
        res = subprocess.run(
            ["rg", "-n", "--no-heading", "--color", "never", "-w", "-F", "-g", "*.py", "-g", "*.kt", "-g", "*.cs"]
            + [a for e in TS_EXTS + (".vue", ".svelte") for a in ("-g", "*" + e)]
            + ["-g", "!**/build/**", "-g", "!**/bin/**", "-g", "!**/obj/**", "-g", "!**/node_modules/**",
               "-g", "!**/dist/**", "-g", "!**/coverage/**", "--", word, base],
            capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired) as e:
        return f"callers failed: {e}"
    defs = set()
    for f, s in find_defs(word, base):  # a C# definition starts at its attributes: skip those lines too
        lines = open(f, encoding="utf-8", errors="replace").read().splitlines()
        ln = s.start
        while ln < s.end and lines[ln - 1].strip().startswith("["):
            defs.add((os.path.normpath(f), ln))
            ln += 1
        defs.add((os.path.normpath(f), ln))
    outlines = {}
    rows = []
    for line in res.stdout.splitlines():
        try:
            f, ln, text = line.split(":", 2)
            ln = int(ln)
        except ValueError:
            continue
        f = os.path.normpath(f)
        if (f, ln) in defs:
            continue
        if f not in outlines:
            outlines[f] = [s for s in symbols_of(f) if s.kind not in ("val", "var")]
        inner = [s for s in outlines[f] if s.start <= ln <= s.end]
        where = max(inner, key=lambda s: s.start).qual if inner else "<top level>"
        rows.append(f"{rel(f)}:{ln}  in {where}:  {text.strip()[:160]}")
    # App and server code first, tests after.
    rows.sort(key=lambda r: is_test_path(r.split(":", 1)[0]))
    if not rows:
        return f"No uses of {word!r} found under {base} (besides its definition)."
    more = f"\n({len(rows) - MAX_CALLERS} more not shown; narrow with path)" if len(rows) > MAX_CALLERS else ""
    return "\n".join(rows[:MAX_CALLERS]) + more


def map_header(overview):
    out = ["# Repo map (generated from the code; line numbers are current)", ""]
    if overview and os.path.isfile(overview):
        out += [open(overview, encoding="utf-8").read().strip(), ""]
    return out


# ---------- .NET map ----------

CS_HTTP_ATTR = re.compile(r'\[(?:[^\]]*,\s*)?Http(Get|Post|Put|Delete|Patch|Head|Options)(?:Attribute)?(?:\(\s*(?:template:\s*)?"([^"]*)")?')
CS_ROUTE_ATTR = re.compile(r'\[(?:[^\]]*,\s*)?Route(?:Attribute)?\(\s*(?:template:\s*)?"([^"]*)"')
CS_MAP_CALL = re.compile(r'\b(\w+)(?:\s*\.\s*|\s*\??\.)Map(Get|Post|Put|Delete|Patch|Methods|Hub|Grpc\w*)\s*(?:<[^>]*>)?\(\s*(?:pattern:\s*)?"([^"]*)"')
CS_MAP_GROUP = re.compile(r'\b(?:var\s+)?(\w+)\s*=\s*(\w+)(?:\s*\.\s*)MapGroup\(\s*"([^"]*)"')
MAP_BUDGET = 16000  # characters (~4k tokens): Bonsai reads ~50 tokens/s


def xml_text(xml, tag):
    m = re.search(rf"<{tag}>\s*([^<]*?)\s*</{tag}>", xml)
    return m.group(1) if m else ""


def dotnet_projects():
    projs = []
    for dirpath, dirnames, filenames in os.walk("."):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS and not d.startswith("."))
        for f in sorted(filenames):
            if f.endswith((".csproj", ".fsproj", ".vbproj")):
                projs.append(os.path.normpath(os.path.join(dirpath, f)))
    return projs


def dotnet_project_info(path, props):
    xml = open(path, encoding="utf-8", errors="replace").read()
    sdk = re.search(r'<Project\s+Sdk="([^"]+)"', xml)
    sdk = sdk.group(1) if sdk else ""
    tfm = xml_text(xml, "TargetFramework") or xml_text(xml, "TargetFrameworks") or xml_text(props, "TargetFramework") or "?"
    refs = [os.path.splitext(os.path.basename(r.replace("\\", "/")))[0]
            for r in re.findall(r'<ProjectReference\s+Include="([^"]+)"', xml)]
    pkgs = re.findall(r'<PackageReference\s+Include="([^"]+)"', xml)
    low = " ".join(pkgs).lower() + " " + sdk.lower()
    test = None
    for name, key in (("xunit", "xunit"), ("NUnit", "nunit"), ("MSTest", "mstest"), ("TUnit", "tunit")):
        if key in low:
            test = name
            break
    if test is None and (re.search(r"<IsTestProject>\s*true", xml, re.I) or "microsoft.net.test.sdk" in low):
        test = "tests"
    kind = test and f"tests: {test}" or ("web" if sdk.endswith(".Web") else "worker" if sdk.endswith(".Worker")
                                         else xml_text(xml, "OutputType").lower() or "library")
    return {"path": path, "dir": os.path.dirname(path) or ".", "name": os.path.splitext(os.path.basename(path))[0],
            "tfm": tfm, "kind": kind, "test": test is not None, "refs": refs}


def dotnet_endpoints(files):
    rows = []
    for f in files:
        text = open(f, encoding="utf-8", errors="replace").read()
        if "Http" not in text and "Map" not in text:
            continue
        lines = text.splitlines()
        syms = cs_symbols(f, text)
        # Controllers: [Route] on the class, [HttpX("...")] / [Route] on the actions
        for c in (s for s in syms if s.kind == "class"):
            ctrl = c.name[:-10] if c.name.endswith("Controller") else c.name
            decl = next((k for k in range(c.start, c.end + 1) if re.search(rf"\b(?:class|record)\s+{re.escape(c.name)}\b", lines[k - 1])), c.start)
            cattrs = cs_attrs_above(lines, decl) + " " + lines[decl - 1]
            rm = CS_ROUTE_ATTR.search(cattrs)
            prefix = rm.group(1) if rm else ""
            for mth in (s for s in syms if s.kind == "method" and s.qual == f"{c.qual}.{s.name}"):
                mdecl = next((k for k in range(mth.start, mth.end + 1) if re.search(rf"\b{re.escape(mth.name)}\s*[<(]", lines[k - 1])), mth.start)
                attrs = cs_attrs_above(lines, mdecl) + " " + lines[mdecl - 1].split("(")[0]
                verbs = CS_HTTP_ATTR.findall(attrs)
                if not verbs:
                    continue
                mroute = CS_ROUTE_ATTR.search(attrs)
                for verb, tmpl in verbs:
                    t = tmpl or (mroute.group(1) if mroute else "")
                    if t.startswith(("/", "~/")):
                        route = t.lstrip("~")
                    else:
                        route = "/" + "/".join(x.strip("/") for x in (prefix, t) if x.strip("/"))
                    route = route.replace("[controller]", ctrl).replace("[action]", mth.name)
                    rows.append((route, f"- {verb.upper()} {route} -> {c.name}.{mth.name} ({rel(f)}:{mdecl})"))
        # Minimal APIs: app.MapGet("/x", ...), groups from MapGroup("/prefix"); matches must start in code
        mask = cs_code_mask(text)
        groups = {}
        for g in CS_MAP_GROUP.finditer(text):
            if mask[g.start()]:
                groups[g.group(1)] = groups.get(g.group(2), "").rstrip("/") + "/" + g.group(3).strip("/")
        for mm in CS_MAP_CALL.finditer(text):
            if not mask[mm.start()]:
                continue
            obj, verb, path = mm.groups()
            route = (groups[obj].rstrip("/") + "/" + path.strip("/")) if obj in groups else path
            route = route if route.startswith("/") else "/" + route
            i = text.count("\n", 0, mm.start()) + 1
            fn = next((s for s in syms if s.start <= i <= s.end and s.kind in ("method", "ctor")), None)
            where = f"in {fn.qual} " if fn else ""
            rows.append((route, f"- {verb.upper()} {route} -> {where}({rel(f)}:{i})"))
    rows.sort(key=lambda r: r[0])
    return [r[1] for r in rows]


def map_dotnet(overview):
    out = map_header(overview)
    sols = [rel(os.path.join(d, f)) for d, _, fs in os.walk(".") if not any(p in SKIP_DIRS or p.startswith(".") and p != "." for p in d.split(os.sep))
            for f in fs if f.endswith((".sln", ".slnx", ".slnf"))]
    props = open("Directory.Build.props", encoding="utf-8", errors="replace").read() if os.path.isfile("Directory.Build.props") else ""
    gj = open("global.json", encoding="utf-8", errors="replace").read() if os.path.isfile("global.json") else ""
    sdk = re.search(r'"version"\s*:\s*"([^"]+)"', gj)
    projs = [dotnet_project_info(p, props) for p in dotnet_projects()]
    if not projs:
        return "\n".join(out + ["No .csproj found under the repo root: the map covers .NET projects only.",
                                "Use outline(file), show(name) and callers(name) to navigate."])
    out += ["## Solution", ""]
    out.append("- " + (", ".join(f"`{s}`" for s in sorted(sols)) or "no .sln file")
               + (f"; SDK pinned in global.json: {sdk.group(1)}" if sdk else "")
               + ("; shared settings in Directory.Build.props" if props else ""))
    # Each source file belongs to the nearest project folder above it.
    dirs = sorted((p["dir"] for p in projs), key=len, reverse=True)
    files_of = {p["dir"]: [] for p in projs}
    loose = []
    for f in source_files(".", (".cs",)):
        owner = next((d for d in dirs if d == "." or f == d or f.startswith(d + os.sep)), None)
        (files_of[owner] if owner is not None else loose).append(f)
    out += ["", "## Projects (kind, target framework, project references)", ""]
    for p in sorted(projs, key=lambda p: (p["test"], p["path"])):
        fs = files_of[p["dir"]]
        n = sum(sum(1 for _ in open(f, encoding="utf-8", errors="replace")) for f in fs)
        refs = f" -> {', '.join(p['refs'])}" if p["refs"] else ""
        out.append(f"- `{p['path']}` ({p['kind']}, {p['tfm']}): {len(fs)} files, {n} lines{refs}")

    def files_section(detail):
        sec = ["", "## Source files by project and folder (lines" + ("" if detail else "; counts only, the repo is large") + ")", ""]
        for p in sorted(projs, key=lambda p: (p["test"], p["path"])):
            fs = files_of[p["dir"]]
            if not fs:
                continue
            sec.append(f"### {p['name']} (`{p['dir']}`)" + (" - tests" if p["test"] else ""))
            groups = {}
            for f in fs:
                sub = os.path.relpath(os.path.dirname(f) or ".", p["dir"])
                groups.setdefault(sub, []).append(f)
            for sub in sorted(groups):
                g = groups[sub]
                if detail:
                    names = ", ".join(f"{os.path.basename(f)[:-3]}({sum(1 for _ in open(f, encoding='utf-8', errors='replace'))})" for f in g)
                    sec.append(f"- `{sub}`: {names}")
                else:
                    sec.append(f"- `{sub}`: {len(g)} files")
            sec.append("")
        if loose:
            sec.append(f"Outside any project: {len(loose)} .cs files")
        return sec

    eps = dotnet_endpoints([f for p in projs if not p["test"] for f in files_of[p["dir"]]] + loose)
    ep_sec = ["", "## HTTP endpoints (method route -> handler, file:line)", ""] + (eps or ["none found (no [HttpGet]-style attributes or MapGet calls)"])
    tail = ["", "(File sizes in lines. Use outline(file) to see a file's types and methods, show(Type.Method) to read one, "
                "callers(name) to see who uses it.)"]
    full = out + files_section(True) + ep_sec + tail
    if len("\n".join(full)) > MAP_BUDGET:
        full = out + files_section(False) + ep_sec + tail
    text = "\n".join(full)
    if len(text) > MAP_BUDGET:
        text = text[:MAP_BUDGET].rsplit("\n", 1)[0] + "\n… (map cut to stay short; use outline and callers)"
    return text


# ---------- frontend (TypeScript/JavaScript) map ----------

FE_EXTS = TS_EXTS + (".vue", ".svelte")
FE_FRAMEWORKS = (("next", "Next.js"), ("nuxt", "Nuxt"), ("@angular/core", "Angular"), ("@remix-run/react", "Remix"),
                 ("react", "React"), ("vue", "Vue"), ("svelte", "Svelte"), ("solid-js", "Solid"), ("vite", "Vite"),
                 ("webpack", "webpack"), ("typescript", "TypeScript"))
FE_TESTING = (("vitest", "Vitest"), ("jest", "Jest"), ("@testing-library/react", "Testing Library (React)"),
              ("@testing-library/vue", "Testing Library (Vue)"), ("@testing-library/angular", "Testing Library (Angular)"),
              ("@testing-library/svelte", "Testing Library (Svelte)"), ("@vue/test-utils", "Vue Test Utils"),
              ("jsdom", "jsdom"), ("happy-dom", "happy-dom"), ("msw", "MSW"), ("karma", "Karma"),
              ("@playwright/test", "Playwright (needs a browser: not in this sandbox)"),
              ("cypress", "Cypress (needs a browser: not in this sandbox)"))
FE_TEST_FILE = re.compile(r"(\.(test|spec)\.[cm]?[jt]sx?$)|(^|/)__tests__/")
FE_ROUTE = re.compile(r"""<Route\b[^>]*?\bpath=\{?["'`]([^"'`]*)["'`]|\bpath\s*:\s*["'`]([^"'`]*)["'`]""")


def fe_package_manager(d):
    for lock, pm in (("pnpm-lock.yaml", "pnpm"), ("yarn.lock", "yarn"), ("package-lock.json", "npm"),
                     ("bun.lockb", "bun"), ("bun.lock", "bun"), ("npm-shrinkwrap.json", "npm")):
        if os.path.isfile(os.path.join(d, lock)):
            return pm
    return "npm (no lockfile)"


def fe_packages():
    pkgs = []
    for dirpath, dirnames, filenames in os.walk("."):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS and not d.startswith("."))
        if "package.json" in filenames:
            try:
                import json
                data = json.load(open(os.path.join(dirpath, "package.json"), encoding="utf-8"))
            except (OSError, ValueError):
                data = {}
            pkgs.append((os.path.normpath(dirpath), data))
    return pkgs


def fe_routes(files):
    rows = []
    for f in files:
        p = f.replace(os.sep, "/")
        # Next.js app router: app/**/page.tsx; pages router: pages/**/*.tsx (not _app, _document, api/)
        m = re.search(r"(?:^|/)app/(.*?)/?page\.[jt]sx?$", p) if "/app/" in "/" + p else None
        if m is not None and re.search(r"(?:^|/)page\.[jt]sx?$", p):
            segs = [s for s in m.group(1).split("/") if s and not (s.startswith("(") and s.endswith(")"))]
            rows.append(("/" + "/".join(segs), f"- /{'/'.join(segs)} -> {rel(f)} (Next.js page)"))
            continue
        m = re.search(r"(?:^|/)pages/(.+)\.[jt]sx?$", p)
        if m and not re.search(r"(^|/)(_app|_document|_error)$|^api/", m.group(1)) and "/components/" not in p:
            route = "/" + re.sub(r"(^|/)index$", "", m.group(1))
            rows.append((route, f"- {route} -> {rel(f)} (Next.js page)"))
            continue
        if not p.endswith(TS_EXTS):
            continue
        text = open(f, encoding="utf-8", errors="replace").read()
        if "router" not in text.lower() and "<Route" not in text:
            continue
        mask = ts_code_mask(text)
        for mm in FE_ROUTE.finditer(text):
            # the match starts in code; the path itself is in a string
            if not mask[mm.start()] and not text.startswith("path", mm.start()):
                continue
            route = mm.group(1) if mm.group(1) is not None else mm.group(2)
            line = text.count("\n", 0, mm.start()) + 1
            rows.append((route, f"- {route or '(index)'} -> {rel(f)}:{line}"))
    rows.sort(key=lambda r: r[0])
    return [r[1] for r in rows]


def map_frontend(overview):
    out = map_header(overview)
    pkgs = fe_packages()
    if not pkgs:
        return "\n".join(out + ["No package.json under the repo root: the map covers JavaScript/TypeScript packages only.",
                                "Use outline(file), show(name) and callers(name) to navigate."])
    deps = {}
    for _, data in pkgs:
        for key in ("dependencies", "devDependencies", "peerDependencies"):
            deps.update(data.get(key) or {})
    root = dict(pkgs[0][1]) if pkgs[0][0] == "." else {}
    out += ["## Packages (package manager from the lockfile; test-related scripts)", ""]
    fw = [name for key, name in FE_FRAMEWORKS if key in deps]
    tl = [name for key, name in FE_TESTING if key in deps]
    out.append(f"- Package manager: {fe_package_manager('.')}; frameworks: {', '.join(fw) or 'none found'}; "
               f"testing: {', '.join(tl) or 'none found'}")
    if root.get("workspaces") or os.path.isfile("pnpm-workspace.yaml"):
        out.append("- Workspaces (monorepo): install and run tests from the root, or per package with the package manager's filter")
    for d, data in pkgs:
        scripts = data.get("scripts") or {}
        keep = {k: v for k, v in scripts.items() if re.search(r"test|vitest|jest|lint|type|check|tsc", k + " " + v)}
        sc = "; ".join(f'{k}: "{v}"' for k, v in keep.items()) or "no test script"
        out.append(f"- `{d}` ({data.get('name', '?')}): {sc}")
    dirs = sorted((d for d, _ in pkgs), key=len, reverse=True)
    files_of = {d: [] for d, _ in pkgs}
    for f in source_files(".", FE_EXTS):
        if f.endswith(".d.ts"):
            continue
        owner = next((d for d in dirs if d == "." or f.startswith(d + os.sep)), None)
        if owner is not None:
            files_of[owner].append(f)

    def lines_in(f):
        return sum(1 for _ in open(f, encoding="utf-8", errors="replace"))

    def files_section(detail):
        sec = ["", "## Source files by package and folder (lines" + ("" if detail else "; counts only, the repo is large")
               + "; tests listed apart)", ""]
        for d, data in pkgs:
            fs = files_of[d]
            if not fs:
                continue
            sec.append(f"### {data.get('name', d)} (`{d}`)")
            for label, pick in (("", lambda f: not FE_TEST_FILE.search(f.replace(os.sep, "/"))),
                                ("tests ", lambda f: FE_TEST_FILE.search(f.replace(os.sep, "/")))):
                groups = {}
                for f in fs:
                    if pick(f):
                        groups.setdefault(os.path.relpath(os.path.dirname(f) or ".", d), []).append(f)
                for sub in sorted(groups):
                    g = groups[sub]
                    if detail:
                        names = ", ".join(f"{os.path.basename(f).rsplit('.', 1)[0]}({lines_in(f)})" for f in g)
                        sec.append(f"- {label}`{sub}`: {names}")
                    else:
                        sec.append(f"- {label}`{sub}`: {len(g)} files")
            sec.append("")
        return sec

    all_files = [f for fs in files_of.values() for f in fs if not FE_TEST_FILE.search(f.replace(os.sep, "/"))]
    routes = fe_routes(all_files)
    rt = ["", "## Routes (path -> file)", ""] + (routes or ["none found (no Next.js pages, <Route path> or router path: entries)"])
    tail = ["", "(File sizes in lines. Use outline(file) to see a file's functions, components and tests, "
                "show(name) or show(Component.handler) to read one, callers(name) to see who uses it.)"]
    full = out + files_section(True) + rt + tail
    if len("\n".join(full)) > MAP_BUDGET:
        full = out + files_section(False) + rt + tail
    text = "\n".join(full)
    if len(text) > MAP_BUDGET:
        text = text[:MAP_BUDGET].rsplit("\n", 1)[0] + "\n… (map cut to stay short; use outline and callers)"
    return text


def cmd_map(flavor="auto", overview=""):
    if flavor == "auto":
        flavor = "dotnet" if dotnet_projects() else "frontend"
    return {"dotnet": map_dotnet, "frontend": map_frontend}[flavor](overview)


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    cmd = argv[1]
    if cmd == "outline" and len(argv) >= 3:
        print(cmd_outline(argv[2]))
    elif cmd == "show" and len(argv) >= 3:
        print(cmd_show(argv[2], argv[3] if len(argv) > 3 and argv[3] else "."))
    elif cmd == "callers" and len(argv) >= 3:
        print(cmd_callers(argv[2], argv[3] if len(argv) > 3 and argv[3] else "."))
    elif cmd == "map":
        print(cmd_map(argv[2] if len(argv) > 2 else "auto", argv[3] if len(argv) > 3 else ""))
    else:
        print(__doc__)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
