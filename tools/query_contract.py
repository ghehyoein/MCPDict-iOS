#!/usr/bin/env python3
"""Reference query helpers for automated data contract tests. No application entry point."""
from contextlib import closing
from pathlib import Path
import json
from data_pipeline import readonly

PRONUNCIATION_KEYS = str.maketrans("ɡ⁰¹²³⁴⁵⁶⁷⁸⁹", "g0123456789")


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
        sql += "NOT EXISTS (SELECT 1 FROM json_each(?) WHERE instr(coalesce(註釋, ''), value) = 0)"
        parameters = [json.dumps(text.split())]
    elif mode == "pronunciation":
        text = text.translate(PRONUNCIATION_KEYS)
        sql += "instr(pronunciation_key(讀音), ?) > 0"
        parameters = [text]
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
        sql += "(instr(pronunciation_key(讀音), ?) = 1) DESC, "
        parameters.append(text)
    sql += "rowid LIMIT 100 OFFSET ?"
    parameters.append(max(0, offset))
    with closing(readonly(database)) as db:
        # Independent oracle for literal matches, including unindexed symbols.
        if mode == "character":
            db.create_function("has_character", 1, lambda group: not requested.isdisjoint(group.split()))
        elif mode == "pronunciation":
            db.create_function("pronunciation_key", 1, lambda value: value.translate(PRONUNCIATION_KEYS))
        cursor = db.execute(sql, parameters)
        columns = [item[0] for item in cursor.description]
        rows = [dict(zip(columns, row)) for row in cursor]
        if mode == "character":
            for row in rows:
                row["字組"] = " ".join(c for c in row["字組"].split() if c in requested)
        return rows


