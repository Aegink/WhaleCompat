#!/usr/bin/env python3
"""Strict entitlement validation for WhaleCompat packaging/project generation.

The App source file is intentionally canonical: ldid and Xcode must receive the
same keys that are checked into the repository.  Short aliases are rejected
instead of being silently rewritten into a temporary generated copy.
"""

from __future__ import annotations

import plistlib
from pathlib import Path
from typing import Dict, Iterable


APP_CANONICAL_ENTITLEMENT_KEYS = frozenset(
    {
        "platform-application",
        "com.apple.private.security.no-sandbox",
        "com.apple.private.persona-mgmt",
        "com.apple.private.security.storage.AppDataContainers",
        "com.apple.private.security.storage.AppBundles",
    }
)

# Historical documentation aliases.  They are not accepted as source keys.
LEGACY_SHORT_ENTITLEMENT_KEYS = frozenset(
    {
        "no-sandbox",
        "persona-mgmt",
        "storage.AppDataContainers",
        "storage.AppBundles",
    }
)


class EntitlementValidationError(ValueError):
    """Raised when an entitlement file is not in the required canonical form."""


def load_entitlements(path: Path) -> Dict[str, object]:
    try:
        data = plistlib.loads(path.read_bytes())
    except Exception as exc:  # plistlib raises several concrete exception types
        raise EntitlementValidationError(f"cannot parse entitlements {path}: {exc}") from exc
    if not isinstance(data, dict):
        raise EntitlementValidationError(f"entitlements {path} must be a plist dictionary")
    return data


def legacy_short_keys(data: Dict[str, object]) -> list[str]:
    return sorted(set(data) & LEGACY_SHORT_ENTITLEMENT_KEYS)


def validate_no_legacy_short_keys(path: Path, *, label: str = "entitlements") -> Dict[str, object]:
    """Reject old short aliases for helper entitlements as well."""
    data = load_entitlements(path)
    short = legacy_short_keys(data)
    if short:
        raise EntitlementValidationError(
            f"{label} {path} contains legacy short entitlement keys {short}. "
            "Use the canonical com.apple.* keys directly; do not rely on a "
            "packaging-time rewrite."
        )
    return data


def validate_app_entitlements(path: Path) -> Dict[str, object]:
    """Validate the exact five-key shell entitlement contract.

    The source file must be canonical and match the checked-in contract.
    Extra keys are rejected too, so packaging cannot silently diverge from
    the Xcode project's signed entitlements.
    """
    data = validate_no_legacy_short_keys(path, label="App entitlements")
    keys = set(data)
    missing = sorted(APP_CANONICAL_ENTITLEMENT_KEYS - keys)
    extra = sorted(keys - APP_CANONICAL_ENTITLEMENT_KEYS)
    problems = []
    if missing:
        problems.append(f"missing canonical keys {missing}")
    if extra:
        problems.append(f"unexpected extra keys {extra}")
    if problems:
        raise EntitlementValidationError(
            f"App entitlements {path} must contain exactly the five canonical "
            f"keys {sorted(APP_CANONICAL_ENTITLEMENT_KEYS)}; "
            + "; ".join(problems)
        )
    return data
