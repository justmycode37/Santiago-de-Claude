"""The language model: Apertus (the Swiss open model) behind an OpenAI-compatible chat endpoint.

Set LLM_BASE_URL (e.g. https://api.publicai.co/v1 or a Swiss AI gateway), LLM_API_KEY and LLM_NAME
(e.g. swiss-ai/Apertus-70B-Instruct-2509); LLM_FAST_NAME is an optional smaller model for reading questions.
Without them Cassie still works: questions are read by rules (reader.py) and only the timetable answers.
"""
from __future__ import annotations

import json
import os
import re
from typing import Any, Protocol

import httpx


class LLMError(RuntimeError):
    pass


class LLM(Protocol):
    name: str

    async def chat(self, messages: list[dict[str, str]], *, fast: bool = False, max_tokens: int = 300,
                   temperature: float = 0.2) -> str: ...


class OpenAICompatible:
    """POST {base}/chat/completions. One shared client, short timeouts: a slow model must not stall a turn forever."""

    def __init__(self, base_url: str, api_key: str, model: str, fast_model: str | None = None,
                 timeout: float = 20.0, client: httpx.AsyncClient | None = None):
        self.base = base_url.rstrip("/")
        self.model, self.fast_model = model, fast_model or model
        self.name = model
        self.client = client or httpx.AsyncClient(timeout=timeout)
        self.headers = {"Authorization": f"Bearer {api_key}"} if api_key else {}

    async def chat(self, messages: list[dict[str, str]], *, fast: bool = False, max_tokens: int = 300,
                   temperature: float = 0.2) -> str:
        body = {"model": self.fast_model if fast else self.model, "messages": messages,
                "max_tokens": max_tokens, "temperature": temperature}
        try:
            r = await self.client.post(f"{self.base}/chat/completions", json=body, headers=self.headers)
            r.raise_for_status()
            data = r.json()
            return str(data["choices"][0]["message"]["content"] or "")
        except (httpx.HTTPError, ValueError, KeyError, IndexError, TypeError) as e:
            raise LLMError(f"{e.__class__.__name__}") from e

    async def aclose(self) -> None:
        await self.client.aclose()


def from_env() -> OpenAICompatible | None:
    base, model = os.environ.get("LLM_BASE_URL", "").strip(), os.environ.get("LLM_NAME", "").strip()
    if not base or not model:
        return None
    return OpenAICompatible(base, os.environ.get("LLM_API_KEY", "").strip(), model,
                            os.environ.get("LLM_FAST_NAME", "").strip() or None)


def first_json_object(text: str) -> dict[str, Any] | None:
    """The first {...} in a model's reply (models wrap JSON in prose or code fences). None if there is none."""
    text = re.sub(r"```(?:json)?", "", text)
    start = text.find("{")
    while start >= 0:
        depth, in_str, esc = 0, False, False
        for i in range(start, len(text)):
            ch = text[i]
            if in_str:
                if esc:
                    esc = False
                elif ch == "\\":
                    esc = True
                elif ch == '"':
                    in_str = False
                continue
            if ch == '"':
                in_str = True
            elif ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    try:
                        obj = json.loads(text[start:i + 1])
                    except ValueError:
                        break
                    return obj if isinstance(obj, dict) else None
        start = text.find("{", start + 1)
    return None
