"""Document tools for the model. read_document always asks first: its text goes to the AI provider."""
from __future__ import annotations

import asyncio
from typing import Any, Dict

from brobuddy_core import documents


async def read_document(path: str, pages: str = "") -> Dict[str, Any]:
    try:
        doc = await asyncio.to_thread(documents.extract, path)
    except documents.DocumentError as error:
        return {"ok": False, "error": str(error), "code": error.code}
    first = documents.parse_pages(pages, doc.page_count)
    return {"ok": True, **doc.card(), "path": doc.path, "content": documents.prompt_block(doc, first)}


async def get_frontmost_document() -> Dict[str, Any]:
    found = await asyncio.to_thread(documents.frontmost_document)
    if not found:
        return {"ok": False, "error": "The front window isn't showing a saved document. Ask the user to drop "
                                      "the file on BroBuddy or say its name."}
    return {"ok": True, **found}


def register_document_tools(registry) -> None:
    registry.register(
        "read_document",
        "Read the text of a PDF, Word (.docx), text, Markdown or RTF file, with [p. N] page markers. Use for "
        "'what does this PDF say' / 'summarize this document'. Answer with page citations like (p. 3). "
        "Long documents come in chunks: pass pages='13-' for the next chunk. The user is asked first.",
        {"type": "object", "properties": {
            "path": {"type": "string", "description": "Absolute path or ~/… path"},
            "pages": {"type": "string", "default": "", "description": "First page to read, e.g. '13-'"},
        }, "required": ["path"]},
    )(read_document)
    registry.register(
        "get_frontmost_document",
        "Path of the document open in the user's front window (Preview, Word, TextEdit…), for 'this document'. "
        "Then call read_document with it.",
        {"type": "object", "properties": {}},
    )(get_frontmost_document)
