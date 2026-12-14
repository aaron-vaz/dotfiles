"""Harness adapters: one module per harness, loaded by name."""

import importlib
import re
from types import ModuleType


def load_adapter(name: str) -> ModuleType:
    if not re.fullmatch(r"[a-z][a-z0-9_]*", name):
        raise ValueError(f"invalid harness name: {name!r}")
    module = f"{__name__}.{name}"
    try:
        return importlib.import_module(module)
    except ModuleNotFoundError as error:
        # a missing dependency inside an adapter must not read as an unknown harness
        if error.name != module:
            raise
        raise ValueError(f"unknown harness: {name}") from error
