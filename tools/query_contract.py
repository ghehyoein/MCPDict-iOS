#!/usr/bin/env python3
"""Reference query helpers for automated data contract tests. No application entry point."""
from contextlib import closing
from pathlib import Path
import json
from data_pipeline import readonly

FIELDS = {"character": "字組", "pronunciation": "讀音", "note": "註釋"}


def expression(text: str, mode: str = "character") -> str:
    text = text.strip()
    if not text:
        raise ValueError("Empty search")
    if mode == "character" and text.upper().startswith("U+"):
        try:
            code = int(text[2:], 16)
            if 0 <= code <= 0x10FFFF and not 0xD800 <= code <= 0xDFFF:
                text = chr(code)
        except ValueError:
            pass
    terms = [c for c in text if not c.isspace()] if mode == "character" else [text]
    quoted = ['"' + term.replace('"', '""') + '"' for term in terms]
    return FIELDS[mode] + " : (" + " OR ".join(quoted) + ")"


def search(database: Path, text: str, mode="character", language="", offset=0):
    text = text.strip()
    if not text or "\0" in text:
        return []
    sql = "SELECT rowid AS id, 字組, 語言, 讀音, 註釋 FROM langs WHERE "
    if mode == "note":
        sql += "NOT EXISTS (SELECT 1 FROM json_each(?) WHERE instr(coalesce(註釋, ''), value) = 0)"
        parameters = [json.dumps(text.split())]
    elif mode == "pronunciation":
        text = text.replace("ɡ", "g")
        sql += "instr(replace(讀音, 'ɡ', 'g'), ?) > 0"
        parameters = [text]
    else:
        sql += "langs MATCH ?"
        parameters = [expression(text, mode)]
    if language:
        sql += " AND 語言 = ?"
        parameters.append(language)
    sql += " ORDER BY "
    if mode == "pronunciation":
        sql += "(instr(replace(讀音, 'ɡ', 'g'), ?) = 1) DESC, "
        parameters.append(text)
    sql += "rowid LIMIT 100 OFFSET ?"
    parameters.append(max(0, offset))
    with closing(readonly(database)) as db:
        cursor = db.execute(sql, parameters)
        columns = [item[0] for item in cursor.description]
        rows = [dict(zip(columns, row)) for row in cursor]
        if mode == "character":
            normalized = text.strip()
            if normalized.upper().startswith("U+"):
                try:
                    normalized = chr(int(normalized[2:], 16))
                except (ValueError, OverflowError):
                    pass
            requested = set(normalized)
            for row in rows:
                row["字組"] = " ".join(c for c in row["字組"].split() if c in requested)
        return rows


