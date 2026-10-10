#!/usr/bin/env python3
"""Read-only catalog coverage and printf contract audit (no network or user preferences)."""
import argparse
import json
import pathlib
import plistlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
LANGUAGES = ("en", "zh-Hans", "ja", "fr")
FORMAT = re.compile(r"%(?:(\d+)\$)?[-+#0 ']*\d*(?:\.\d+)?(hh|ll|h|l|L|z|t|j)?([@diuoxXfFeEgGaAcCsSp%])")


def signature(value):
    if "%" in FORMAT.sub("", value):
        raise ValueError(f"Unsupported or malformed format token: {value!r}")
    result = {}
    position = 1
    for match in FORMAT.finditer(value):
        if match[3] == "%":
            continue
        index = int(match[1]) if match[1] else position
        argument = (match[2] or "", match[3])
        if index in result and result[index] != argument:
            raise ValueError(f"Conflicting argument types at position {index}: {value!r}")
        result[index] = argument
        if not match[1]:
            position += 1
    return result


def units(node):
    if "stringUnit" in node:
        yield node["stringUnit"]
    for child in node.get("variations", {}).values():
        for variant in child.values():
            yield from units(variant)


def expanded_values(node):
    """Expand plural substitutions before checking the original argument contract."""
    for unit in units(node):
        values = [unit.get("value", "")]
        for name, substitution in node.get("substitutions", {}).items():
            variants = list(units(substitution))
            specifier = "%" + str(substitution["argNum"]) + "$" + substitution["formatSpecifier"]
            values = [value.replace("%#@" + name + "@", variant["value"].replace("%arg", specifier))
                      for value in values for variant in variants]
        yield from values


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stringsdata-root", type=pathlib.Path,
                        help="Fresh Xcode build directory, to check compiler-extracted SwiftUI keys too")
    args = parser.parse_args()
    errors = []
    catalogs = {}
    for name in ("Localizable", "InfoPlist"):
        data = json.loads((ROOT / "Resources" / (name + ".xcstrings")).read_text())
        catalogs[name] = data["strings"]
        if data["sourceLanguage"] != "en":
            errors.append(name + ": expected English source language")
        for key, entry in data["strings"].items():
            if not key:
                continue
            expected = signature(key) if name == "Localizable" else {}
            for language in LANGUAGES:
                translated = list(units(entry.get("localizations", {}).get(language, {})))
                if not translated:
                    errors.append(f"{name}: missing {language}: {key!r}")
                for unit in translated:
                    if unit.get("state") != "translated" or not unit.get("value", "").strip():
                        errors.append(f"{name}: unfinished {language}: {key!r}")
                for substitution in entry.get("localizations", {}).get(language, {}).get("substitutions", {}).values():
                    for unit in units(substitution):
                        if unit.get("state") != "translated" or not unit.get("value"):
                            errors.append(f"{name}: unfinished plural {language}: {key!r}")
                for value in expanded_values(entry.get("localizations", {}).get(language, {})):
                    if signature(value) != expected:
                        errors.append(f"{name}: argument mismatch {language}: {key!r}")
        print(f"{name}: {sum(bool(k) for k in data['strings'])} keys × {len(LANGUAGES)} languages")

    required = set()
    for source in (ROOT / "Sources").rglob("*.swift"):
        text = source.read_text()
        pattern = r'(?:L10n\.(?:text|format)|NumericSlider\(title:)\s*\(?\s*"((?:[^"\\]|\\.)*)"'
        for match in re.finditer(pattern, text):
            required.add(json.loads('"' + match[1] + '"'))
    # Validator display names are deliberately separate from stable serialized choices.
    required.update(("cover scale", "font size", "color component", "disc transition duration",
                     "layout", "vertical alignment", "metadata position", "disc label position",
                     "resolution", "output format", "audio quality", "CJK variant"))
    required.update(("Cover palette", "Dark palette", "Light palette"))
    extracted = 0
    if args.stringsdata_root:
        files = list(args.stringsdata_root.rglob("*.stringsdata"))
        if not files:
            errors.append("No compiler extraction files found in the supplied build directory")
        for path in files:
            data = json.loads(path.read_text())
            for item in data.get("tables", {}).get("Localizable", []):
                required.add(item["key"])
                extracted += 1
    for key in sorted(required):
        if key and key not in catalogs["Localizable"]:
            errors.append(f"Source key missing from catalog: {key!r}")
    info = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
    for key, value in info.items():
        if key.endswith("UsageDescription"):
            entry = catalogs["InfoPlist"].get(key, {})
            english = entry.get("localizations", {}).get("en", {}).get("stringUnit", {}).get("value")
            if english != value:
                errors.append(f"Permission fallback and English catalog disagree: {key}")
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print(f"PASS: {len(required)} required keys; {extracted} compiler-extracted occurrences; format contracts intact")
    return 0


if __name__ == "__main__":
    sys.exit(main())
