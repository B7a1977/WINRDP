#!/usr/bin/env python3
"""Checks that every UI string has an Arabic translation. `--list` prints the keys found in the code."""
import pathlib, re, sys

root = pathlib.Path(__file__).resolve().parent.parent
code = "\n".join(p.read_text(encoding="utf-8") for p in sorted((root / "App").rglob("*.swift")))
keys = set(re.findall(r'\b(?:L|row)\("((?:[^"\\]|\\.)*)"', code))
# Strings reached through variables: preset names and loudness targets.
presets = (root / "Packages/MawjaCore/Sources/MawjaCore/Model/VoicePreset.swift").read_text(encoding="utf-8")
keys |= set(re.findall(r'make\("\w+", "([^"]+)"', presets))
keys |= set(re.findall(r'\("([^"]+)", -\d+\)', code))

if "--list" in sys.argv:
    print("\n".join(sorted(keys)))
    sys.exit()

def table(lang):
    text = (root / f"App/Resources/{lang}.lproj/Localizable.strings").read_text(encoding="utf-8")
    return dict(re.findall(r'^"((?:[^"\\]|\\.)*)" = "((?:[^"\\]|\\.)*)";$', text, re.M))

spec = lambda s: sorted(re.findall(r"%(?:\d+\$)?[@d]", s))
failed = False
for lang in ("en", "ar"):
    t = table(lang)
    for k in sorted(keys - t.keys()):
        print(f"{lang}: missing {k!r}"); failed = True
    for k in sorted(t.keys() - keys):
        print(f"{lang}: unused {k!r}"); failed = True
    for k, v in t.items():
        if spec(k) != spec(v):
            print(f"{lang}: placeholder mismatch in {k!r}"); failed = True
print("strings:", len(keys), "FAILED" if failed else "ok")
sys.exit(failed)
