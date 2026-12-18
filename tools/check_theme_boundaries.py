"""Check theme boundaries without building the app. Run from any directory."""
from pathlib import Path
import re
import sys

APP = Path(__file__).resolve().parents[1] / "mtsk"
UI = APP / "Presentation"
errors = []


def forbid(path, pattern):
    for number, line in enumerate(path.read_text().splitlines(), 1):
        if not line.lstrip().startswith("//") and re.search(pattern, line):
            errors.append(f"{path.relative_to(APP)}:{number} unexpected theme dependency: {line.strip()}")


# Requests and persisted reader choices must not inspect the current application skin.
skin = r"\b(?:AppTheme|AppSkin\w*|\w+AppearanceKind)\b"
for layer in ("Application", "Domain", "Core"):
    for file in (APP / layer).rglob("*.swift"):
        forbid(file, skin)
forbid(UI / "Reader/ReaderAppearanceLibrary.swift", skin)
forbid(UI / "DesignSystem/AppSkin.swift", r'reader\.theme\.|ReaderPreferencesStore|ReaderAppearanceLibrary')
for file in (UI / "DesignSystem").glob("*Theme.swift"):
    forbid(file, r"\b(?:\w+ViewModel|DependencyContainer|URLSession|ReaderPreferencesStore)\b")

# Each shared action has one definition. Layouts can place the component anywhere.
for name, ids in {
    "Root/BookshelfHomePane": ["bookshelf.selection.start", "bookshelf.display.toggle", "bookshelf.continue"],
    "Detail/BookDetailView": ["detail.startReading.button", "detail.addToBookshelf.button"],
    "Discover/DiscoverView": ["discover.source.settings", "discover.source.controls", "discover.mode"],
    "Shared/CatalogPageView": ["catalog.refresh.button", "catalog.reverse.button", "catalog.sourceSwitch.button"],
}.items():
    source = (UI / (name + ".swift")).read_text()
    for identifier in ids:
        count = source.count(f'"{identifier}"')
        if count != 1:
            errors.append(f"{name}: expected one shared {identifier}, found {count}")

if errors:
    sys.exit("\n".join(errors))
print("Theme boundary checks passed")
