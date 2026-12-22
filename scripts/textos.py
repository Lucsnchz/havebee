"""La parte de scripts/textos.sh que mira el código y el catálogo."""
import glob, json, os, re, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CATALOG = os.path.join(ROOT, "Resources/Localizable.xcstrings")
FIXED = os.path.join(ROOT, "scripts/textos-fijos.txt")


def literals(text):
    """(inicio, fin, está dentro de otro) de cada texto entre comillas. Saltea comentarios y los #"…"#."""
    n = len(text)

    def string(i):
        quote = '"""' if text.startswith('"""', i) else '"'
        j, nested = i + len(quote), []
        while j < n:
            if text.startswith(quote, j):
                return j + len(quote), nested
            if text[j] != "\\":
                j += 1
            elif text[j + 1] != "(":
                j += 2
            else:
                depth, j = 1, j + 2
                while depth:
                    if text[j] == '"':
                        end, inner = string(j)
                        nested += [(j, end)] + inner
                        j = end
                        continue
                    depth += {"(": 1, ")": -1}.get(text[j], 0)
                    j += 1
        raise ValueError("texto sin cerrar")

    i = 0
    while i < n:
        if text.startswith("//", i):
            i = text.find("\n", i)
            if i < 0:
                return
        elif text.startswith("/*", i):
            i = text.index("*/", i) + 2
        elif raw := re.compile(r'(#+)("""|")').match(text, i):
            i = text.index(raw.group(2) + raw.group(1), raw.end()) + len(raw.group(0))
        elif text[i] == '"':
            end, nested = string(i)
            yield i, end, False
            yield from ((a, b, True) for a, b in nested)
            i = end
        else:
            i += 1


SPANISH = re.compile(r"[áéíóúñÁÉÍÓÚÑ¿¡«»…]|\b(el|la|los|las|de|que|no|un|una|con|para|sin|tu|tus|en|se|por|es|y|o|ya|al|del|a)\b")
LABEL = re.compile(r"^[A-ZÁÉÍÓÚ¿¡][a-záéíóúñ]+( |$|:|,|\.)")


def words(text):
    return set(re.findall(r"[a-záéíóúñü]{4,}", text.lower()))


def spanish_words(catalog):
    """Las que usan los textos en español y ninguna traducción: así «3 comandos» se reconoce sin tildes ni artículos."""
    found, english = set(), set()
    for key, entry in catalog["strings"].items():
        if entry.get("shouldTranslate") is not False:
            found |= words(key)
            english |= set().union(*map(words, values(entry)))
    return found - english


def looks_like_text(literal, spanish=frozenset()):
    plain = re.sub(r"\\\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)", "0", literal.strip('"')).strip()
    if re.fullmatch(r"-{1,2}[\w-]+(=\S*)?", plain):  # una opción de un comando: «--no-color»
        return False
    return bool(re.search("[A-Za-zÁ-ú]{2}", plain)) and bool(
        SPANISH.search(plain) or LABEL.match(plain) or (not re.search(r"[/_=]|\w\.\w", plain) and words(plain) & spanish))


def used(folder):
    """Dónde encontró el compilador cada texto traducible, y los archivos que lo dicen."""
    places, files = {}, []
    for path in glob.glob(folder + "/*.stringsdata"):
        data = json.load(open(path))
        source = data["source"]
        if not os.path.exists(source):
            os.remove(path)
            continue
        if not source.startswith(ROOT + "/Sources/"):
            continue
        files.append(path)
        for table in data.get("tables", {}).values():
            for item in table:
                where = item["location"]
                places.setdefault(source, {})[where["startingLine"], where["startingColumn"]] = item["key"]
    return places, files


def loose(places, fixed, spanish=frozenset()):
    """Lo que parece un texto para mostrar y no pasa por el catálogo: (archivo, línea, texto, inicio, fin, está dentro de otro)."""
    for source in sorted(glob.glob(ROOT + "/Sources/**/*.swift", recursive=True)):
        text, name = open(source).read(), os.path.relpath(source, ROOT + "/Sources")
        for start, end, nested in literals(text):
            line = text.count("\n", 0, start) + 1
            column = len(text[text.rfind("\n", 0, start) + 1:start].encode()) + 1
            if text[:start].endswith("comment: "):  # una nota para el que traduce
                continue
            if (line, column) in places.get(source, {}) or not looks_like_text(text[start:end], spanish):
                continue
            plain = " ".join(text[start:end].strip('"').split())
            if not any(plain == one or one == "*" or (one.endswith("…") and plain.startswith(one[:-1])) for one in fixed.get(name, ())):
                yield name, line, plain, start, end, nested


def fixed_texts():
    found, name = {}, None
    for line in open(FIXED).read().splitlines():
        if line.endswith(".swift") and "/" in line:
            name = line
        elif line and not line.startswith("# "):
            found.setdefault(name, set()).add(line)
    return found


PLACE = re.compile(r"%(?:(\d+)\$)?(#@\w+@|lld|llu|ld|d|lf|f|@|\.\d+f)")


def places_in(text):
    """Los datos que lleva un texto, por posición: [«@», «lld»]."""
    found = {}
    for order, item in enumerate(PLACE.finditer(text.replace("%%", "")), 1):
        found[int(item.group(1) or order)] = item.group(2)
    return found


def values(entry):
    unit = entry.get("localizations", {}).get("en", {})
    if "stringUnit" in unit:
        return [unit["stringUnit"]["value"]]
    return [case["stringUnit"]["value"] for case in unit.get("variations", {}).get("plural", {}).values()]


def problems(catalog):
    for key, entry in sorted(catalog["strings"].items()):
        if entry.get("shouldTranslate") is False:
            continue
        if entry.get("extractionState") == "stale":
            yield "sobra", key
        elif not values(entry):
            yield "falta", key
        elif any(places_in(value) != places_in(key) for value in values(entry)) and "%#@" not in key:
            yield "datos distintos", key


def main():
    folder, check = sys.argv[1], "--check" in sys.argv
    places, files = used(folder)
    with tempfile.TemporaryDirectory() as temp:
        copy = os.path.join(temp, "Localizable.xcstrings")
        open(copy, "w").write(open(CATALOG).read())
        subprocess.run(["xcrun", "xcstringstool", "sync", copy] + [part for file in files for part in ("--stringsdata", file)], check=True)
        catalog = json.load(open(copy))
        for key, entry in catalog["strings"].items():
            # Sin palabras («·», «%lld»): no hay nada que traducir. Las comillas y el «84 %» sí cambian con el idioma.
            if not re.search("[A-Za-zÁ-ú«%]", PLACE.sub("", key)):
                entry["shouldTranslate"] = False
        if not check:
            json.dump(catalog, open(CATALOG, "w"), ensure_ascii=False, indent=2, sort_keys=True)
    found = list(problems(catalog))
    for kind, key in found:
        print(f"{kind}: {key!r}")
    outside = list(loose(places, fixed_texts(), spanish_words(catalog)))
    for name, line, plain, *_ in outside:
        print(f"sin traducir: {name}:{line}: {plain[:150]}")
    print(f"{len(catalog['strings'])} textos en el catálogo, {len(found)} con problemas, {len(outside)} fuera de él")
    sys.exit(1 if check and (found or outside) else 0)


if __name__ == "__main__":
    main()
