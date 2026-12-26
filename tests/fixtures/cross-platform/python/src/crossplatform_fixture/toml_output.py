"""The one module that needs the toml extra."""

import tomli_w


def as_toml(table: dict) -> str:
    """Write a table as TOML."""
    return tomli_w.dumps(table)
