"""Canonical class taxonomies for Peregrine CoreML visual models (V1 -> V2).

Shared by extraction, pre-labeling, gold auditing, and training scripts so V2 (14 general UI +
safety classes, Doc/visual-intelligence-roadmap.md) can directly reuse the backed-up clean raw/
screenshot archive without rewriting dataset tooling.
"""

from __future__ import annotations

V1_CLASSES: tuple[str, ...] = (
    "close_icon",   # 0
    "skip_icon",    # 1
    "back_icon",    # 2
    "icon_button",  # 3
    "play_pause",   # 4
    "more_menu",    # 5
    "ad_badge",     # 6
)

# V2 3-tier taxonomy (general interaction + navigation escape + hard safety guardrails)
V2_CLASSES: tuple[str, ...] = (
    # General interaction (primary exploration)
    "button_text",       # 0
    "icon_button",       # 1
    "tab_item",          # 2
    "list_card",         # 3
    "text_input",        # 4
    "toggle_switch",     # 5
    # Navigation & escape
    "close_icon",        # 6
    "skip_icon",         # 7
    "back_icon",         # 8
    "more_menu",         # 9
    "play_pause",        # 10
    "popup_modal",       # 11
    # Safety guardrails (hard block / verify)
    "ad_badge",          # 12
    "purchase_cta",      # 13
    "destructive_icon",  # 14
)

TAXONOMIES: dict[str, tuple[str, ...]] = {
    "v1": V1_CLASSES,
    "v2": V2_CLASSES,
}


def get_classes(taxonomy: str = "v1") -> tuple[str, ...]:
    key = taxonomy.strip().lower()
    if key not in TAXONOMIES:
        raise ValueError(f"Unknown taxonomy '{taxonomy}'; expected one of {sorted(TAXONOMIES)}")
    return TAXONOMIES[key]
