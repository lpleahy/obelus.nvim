#!/usr/bin/env python3
"""Generate lua/obelus/entities.lua, the HTML5 named character references that
CommonMark decodes (the names that end in ";"), from WHATWG's entities.json.

    curl -sS -o entities.json https://html.spec.whatwg.org/entities.json
    python3 -I scripts/gen_entities.py entities.json > lua/obelus/entities.lua

The input must match the pinned sha256 below; a different file is refused, so
the module changes only when the pin is changed on purpose. Not on the
plugin's runtime path: Neovim never loads this script.
"""
import hashlib
import json
import sys

URL = "https://html.spec.whatwg.org/entities.json"
SHA256 = "d741d877ac77c4194c4ad526b5b4a19aef8dfe411ab840a466891cdbb9f362e6"
COMMAND = "python3 -I scripts/gen_entities.py entities.json > lua/obelus/entities.lua"


def lua_string(text):
    out = []
    for b in text.encode("utf-8"):
        if 0x20 <= b < 0x7F and chr(b) not in '"\\':
            out.append(chr(b))
        else:
            out.append("\\%d" % b)
    return '"' + "".join(out) + '"'


def main(path):
    data = open(path, "rb").read()
    got = hashlib.sha256(data).hexdigest()
    if got != SHA256:
        sys.exit("gen_entities: %s has sha256 %s, not the pinned %s" % (path, got, SHA256))
    table = json.loads(data)
    rows = []
    for key in sorted(table):
        if not (key.startswith("&") and key.endswith(";")):
            continue  # legacy names without ";": CommonMark does not decode them
        chars = "".join(chr(cp) for cp in table[key]["codepoints"])
        assert chars == table[key]["characters"], key
        rows.append('  ["%s"] = %s,' % (key[1:-1], lua_string(chars)))
    print("-- GENERATED: do not edit. The HTML5 named character references that end in")
    print('-- ";" (%d names), as CommonMark decodes them: name -> UTF-8 text (one or' % len(rows))
    print("-- two code points). Loaded only for an address that holds a \"&\".")
    print("-- Source: %s" % URL)
    print("-- sha256: %s" % SHA256)
    print("-- Generator: %s" % COMMAND)
    print("return {")
    print("\n".join(rows))
    print("}")


if __name__ == "__main__":
    main(sys.argv[1])
