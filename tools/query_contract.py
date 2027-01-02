#!/usr/bin/env python3
"""Reference query helpers for automated data contract tests. No application entry point."""
from contextlib import closing
from pathlib import Path
import unicodedata
import re
from itertools import product
from data_pipeline import readonly

PRONUNCIATION_KEYS = str.maketrans("ɡ⁰¹²³⁴⁵⁶⁷⁸⁹", "g0123456789")


def spellings(term):
    if any(0xF900 <= ord(c) <= 0xFAFF or 0x2F800 <= ord(c) <= 0x2FA1F for c in term):
        return {term}
    nfd = unicodedata.normalize("NFD", term)
    nfc = unicodedata.normalize("NFC", term)
    variants = {term, nfc, nfd}
    if len(nfc.encode()) <= 128 and nfd != nfc:
        pieces = [{s, unicodedata.normalize("NFC", s)} for s in re.findall(r"[^\u0300-\u036f][\u0300-\u036f]*|[\u0300-\u036f]+", nfd)]
        if sum(len(piece) > 1 for piece in pieces) <= 3:
            variants.update("".join(seq) for seq in product(*pieces))
    return variants


def characters(text: str) -> set[str]:
    result = set()
    for token in text.split():
        if token.upper().startswith("U+"):
            digits = token[2:]
            if not digits or any(c not in "0123456789abcdefABCDEF" for c in digits):
                continue
            code = int(digits, 16)
            if code > 0x10FFFF or 0xD800 <= code <= 0xDFFF:
                continue
            token = chr(code)
        result.update(c for c in token if not c.isspace() and c != "\0")
    return result


def search(database: Path, text: str, mode="character", language="", offset=0):
    text = text.strip()
    if not text or "\0" in text:
        return []
    sql = "SELECT rowid AS id, 字組, 語言, 讀音, 註釋 FROM langs WHERE "
    if mode == "note":
        terms = [spellings(part) for part in text.split()]

        def matches_note(note, language, reading):
            inline = ""
            if reading.endswith("〛") and "〚" in reading:
                inline = reading[reading.index("〚"):]
            elif language == "廣韻" and len(reading.split("/")) == 24:
                inline = "/".join(reading.split("/")[18:])
            elif language == "白－沙上古" and " (" in reading:
                inline = reading[reading.index(" (") + 1:]
            return all(any(form in (note or "") or form in inline for form in term) for term in terms)

        sql += "matches_note(註釋, 語言, 讀音)"
        parameters = []
    elif mode == "pronunciation":
        variants = spellings(text.translate(PRONUNCIATION_KEYS))

        def position(language, reading):
            value = reading.translate(PRONUNCIATION_KEYS)
            # Default transcription choices, plus the textual description fields.
            fields = value.strip("*").split("/")
            if language == "廣韻" and len(fields) == 24:
                targets = [fields[i] for i in (0, 13, 14)] + fields[18:]
            elif language == "中原音韻" and len(fields) == 5:
                targets = fields[4:]
            elif language == "中唐" and len(fields) == 2:
                targets = fields[:1]
            else:
                targets = [value]
            if any(field.startswith(tuple(variants)) for field in targets):
                return 1
            return 2 if any(form in field for field in targets for form in variants) else 0

        sql += "position_of_reading(語言, 讀音) > 0"
        parameters = []
    elif mode == "character":
        requested = characters(text)
        sql += "has_character(字組)"
        parameters = []
    else:
        raise ValueError(mode)
    if language:
        sql += " AND 語言 = ?"
        parameters.append(language)
    sql += " ORDER BY "
    if mode == "pronunciation":
        sql += "position_of_reading(語言, 讀音), "
    sql += "rowid LIMIT 100 OFFSET ?"
    parameters.append(max(0, offset))
    with closing(readonly(database)) as db:
        # Independent oracle for literal matches, including unindexed symbols.
        if mode == "character":
            db.create_function("has_character", 1, lambda group: not requested.isdisjoint(group.split()))
        elif mode == "pronunciation":
            db.create_function("position_of_reading", 2, position)
        elif mode == "note":
            db.create_function("matches_note", 3, matches_note)
        cursor = db.execute(sql, parameters)
        columns = [item[0] for item in cursor.description]
        rows = [dict(zip(columns, row)) for row in cursor]
        if mode == "character":
            for row in rows:
                row["字組"] = " ".join(c for c in row["字組"].split() if c in requested)
        return rows


