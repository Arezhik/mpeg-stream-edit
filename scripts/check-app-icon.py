#!/usr/bin/env python3
"""Check the MPEG Stream Edit macOS app icon catalog and an optional built app."""

from __future__ import annotations

import argparse
import json
import plistlib
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ICONSET = ROOT / "App" / "Assets.xcassets" / "AppIcon.appiconset"
PROJECT = ROOT / "App" / "project.yml"
EXPECTED_POINTS = (16, 32, 128, 256, 512)
EXPECTED_SCALES = (1, 2)
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"


class IconCheckError(Exception):
    """The app icon catalog or built app failed a check."""


def fail(message: str) -> None:
    raise IconCheckError(message)


def unquote(value: str) -> str:
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
        return value[1:-1]
    return value


def line_indent(line: str) -> int:
    count = 0
    for char in line:
        if char == " ":
            count += 1
            continue
        if char == "\t":
            fail("App/project.yml uses a tab for indentation")
        break
    return count


def parse_scalar(text: str) -> tuple[str, str]:
    if ":" not in text:
        fail(f"App/project.yml has a line that is not key: value: {text!r}")
    key, value = text.split(":", 1)
    key = key.strip()
    if not key:
        fail(f"App/project.yml has an empty key near {text!r}")
    return key, unquote(value.strip())


def mapping_entries(lines: list[str]) -> dict[str, tuple[str, list[str]]]:
    """Parse one YAML mapping. Nested blocks stay as raw child lines."""
    content = [
        (index, line)
        for index, line in enumerate(lines)
        if line.strip() and not line.strip().startswith("#")
    ]
    if not content:
        return {}
    base = min(line_indent(line) for _, line in content)
    entries: dict[str, tuple[str, list[str]]] = {}
    position = 0
    while position < len(lines):
        line = lines[position]
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            position += 1
            continue
        indent = line_indent(line)
        if indent != base:
            fail(f"App/project.yml has unexpected indentation near {stripped!r}")
        if stripped.startswith("- "):
            fail(f"App/project.yml mapping contains a list near {stripped!r}")
        key, value = parse_scalar(stripped)
        if key in entries:
            fail(f"App/project.yml repeats key {key}")
        position += 1
        children: list[str] = []
        while position < len(lines):
            nxt = lines[position]
            if nxt.strip() and line_indent(nxt) <= base:
                break
            children.append(nxt)
            position += 1
        entries[key] = (value, children)
    return entries


def parse_source_list(lines: list[str]) -> list[dict[str, str]]:
    items: list[dict[str, str]] = []
    current: dict[str, str] | None = None
    base: int | None = None
    for line in lines:
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        indent = line_indent(line)
        if stripped.startswith("- "):
            if base is None:
                base = indent
            elif indent != base:
                fail("App/project.yml source list is indented inconsistently")
            if current is not None:
                items.append(current)
            current = {}
            rest = stripped[2:].strip()
            if rest:
                key, value = parse_scalar(rest)
                current[key] = value
            continue
        if current is None:
            fail(f"App/project.yml source list has a stray line: {stripped!r}")
        key, value = parse_scalar(stripped)
        current[key] = value
    if current is not None:
        items.append(current)
    return items


def catalog_source(sources: list[dict[str, str]]) -> dict[str, str]:
    matches = []
    for item in sources:
        path = item.get("path", "").replace("\\", "/").rstrip("/")
        if path in {"Assets.xcassets", "./Assets.xcassets"}:
            matches.append(item)
    if len(matches) != 1:
        fail("MPEGStreamEdit sources must include Assets.xcassets")
    return matches[0]


def check_project() -> None:
    if not PROJECT.is_file():
        fail("missing App/project.yml")
    entries = mapping_entries(PROJECT.read_text(encoding="utf-8").splitlines())
    if "targets" not in entries:
        fail("App/project.yml has no targets")
    targets = mapping_entries(entries["targets"][1])
    if "MPEGStreamEdit" not in targets:
        fail("App/project.yml has no MPEGStreamEdit target")
    target = mapping_entries(targets["MPEGStreamEdit"][1])
    if "sources" not in target:
        fail("MPEGStreamEdit target has no sources")
    source = catalog_source(parse_source_list(target["sources"][1]))
    if source.get("type") != "file":
        fail("Assets.xcassets source must set type: file")
    if "settings" not in target:
        fail("MPEGStreamEdit target has no settings")
    settings = mapping_entries(target["settings"][1])
    if "base" not in settings:
        fail("MPEGStreamEdit settings have no base")
    base = mapping_entries(settings["base"][1])
    icon = base.get("ASSETCATALOG_COMPILER_APPICON_NAME")
    if icon is None or icon[0] != "AppIcon":
        found = None if icon is None else icon[0]
        fail(
            "MPEGStreamEdit settings.base must set "
            f"ASSETCATALOG_COMPILER_APPICON_NAME to AppIcon (found {found!r})"
        )


def parse_point_size(value: str, index: int) -> int:
    parts = value.split("x")
    if len(parts) != 2 or not parts[0].isdigit() or not parts[1].isdigit():
        fail(f"images[{index}] has size {value!r}; expected <pt>x<pt>")
    width = int(parts[0])
    height = int(parts[1])
    if parts[0] != str(width) or parts[1] != str(height) or width != height:
        fail(f"images[{index}] has size {value!r}; expected a square point size")
    if width not in EXPECTED_POINTS:
        fail(
            f"images[{index}] has size {value!r}; "
            "expected 16, 32, 128, 256, or 512 pt"
        )
    return width


def parse_scale(value: str, index: int) -> int:
    if len(value) < 2 or not value.endswith("x") or not value[:-1].isdigit():
        fail(f"images[{index}] has scale {value!r}; expected 1x or 2x")
    scale = int(value[:-1])
    if value[:-1] != str(scale) or scale not in EXPECTED_SCALES:
        fail(f"images[{index}] has scale {value!r}; expected 1x or 2x")
    return scale


def png_pixel_size(path: Path) -> tuple[int, int]:
    data = path.read_bytes()
    if len(data) < 24 or not data.startswith(PNG_SIGNATURE):
        fail(f"{path.name} is not a PNG")
    length = int.from_bytes(data[8:12], "big")
    if data[12:16] != b"IHDR" or length < 8:
        fail(f"{path.name} is missing a PNG IHDR chunk")
    width = int.from_bytes(data[16:20], "big")
    height = int.from_bytes(data[20:24], "big")
    if width <= 0 or height <= 0:
        fail(f"{path.name} has invalid PNG dimensions {width}x{height}")
    return width, height


def check_catalog() -> None:
    if not ICONSET.is_dir():
        fail("missing App/Assets.xcassets/AppIcon.appiconset")
    contents_path = ICONSET / "Contents.json"
    if not contents_path.is_file():
        fail("missing App/Assets.xcassets/AppIcon.appiconset/Contents.json")
    try:
        catalog = json.loads(contents_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        fail(f"AppIcon Contents.json is not valid JSON: {exc}")
    if not isinstance(catalog, dict):
        fail("AppIcon Contents.json must be an object")
    images = catalog.get("images")
    if not isinstance(images, list):
        fail("AppIcon Contents.json must contain an images array")
    if len(images) != 10:
        fail(f"AppIcon Contents.json has {len(images)} images; expected 10 macOS slots")

    expected = {(point, scale) for point in EXPECTED_POINTS for scale in EXPECTED_SCALES}
    seen: set[tuple[int, int]] = set()
    filenames: list[tuple[str, int]] = []
    for index, image in enumerate(images):
        if not isinstance(image, dict):
            fail(f"images[{index}] is not an object")
        for key in ("idiom", "size", "scale", "filename"):
            value = image.get(key)
            if not isinstance(value, str) or not value:
                fail(f"images[{index}] is missing {key}")
        if image["idiom"] != "mac":
            fail(f"images[{index}] idiom is {image['idiom']!r}; expected mac")
        point = parse_point_size(image["size"], index)
        scale = parse_scale(image["scale"], index)
        slot = (point, scale)
        if slot in seen:
            fail(f"duplicate macOS slot {point} pt at {scale}x")
        seen.add(slot)
        filename = image["filename"]
        if Path(filename).name != filename or filename in {".", ".."}:
            fail(f"images[{index}] filename must be a single PNG file name")
        if not filename.endswith(".png"):
            fail(f"images[{index}] filename {filename!r} must end in .png")
        filenames.append((filename, point * scale))

    missing = expected - seen
    if missing:
        listed = ", ".join(f"{point}pt @{scale}x" for point, scale in sorted(missing))
        fail(f"AppIcon Contents.json is missing macOS slots: {listed}")

    names = [name for name, _pixels in filenames]
    if len(set(names)) != len(names):
        fail("AppIcon filenames are not unique")

    present: list[str] = []
    unexpected: list[str] = []
    for entry in ICONSET.iterdir():
        if entry.name == "Contents.json" and entry.is_file():
            continue
        if entry.is_file() and entry.suffix == ".png":
            present.append(entry.name)
        else:
            unexpected.append(entry.name)
    if unexpected:
        fail("AppIcon.appiconset has unexpected entries: " + ", ".join(sorted(unexpected)))
    if sorted(present) != sorted(names):
        fail(
            "AppIcon PNG files "
            f"{sorted(present)} do not match Contents.json {sorted(names)}"
        )

    icon_root = ICONSET.resolve()
    for name, pixels in filenames:
        path = (ICONSET / name).resolve()
        if path.parent != icon_root or not path.is_file():
            fail(f"missing AppIcon PNG {name}")
        width, height = png_pixel_size(path)
        if width != pixels or height != pixels:
            fail(f"{name} is {width}x{height}; expected {pixels}x{pixels}")


def identifies_app_icon(value: object) -> bool:
    if not isinstance(value, str):
        return False
    token = value.strip()
    lowered = token.lower()
    if lowered.endswith(".icns"):
        token = token[: -len(".icns")]
    return token == "AppIcon"


def check_app(app: Path) -> None:
    bundle = app.expanduser()
    if not bundle.is_dir():
        fail(f"app bundle is not a directory: {bundle}")
    resources = bundle / "Contents" / "Resources"
    icns = resources / "AppIcon.icns"
    car = resources / "Assets.car"
    icns_ok = icns.is_file() and icns.stat().st_size > 0
    car_ok = False
    if car.is_file() and car.stat().st_size > 0:
        car_ok = b"AppIcon" in car.read_bytes()
    if not icns_ok and not car_ok:
        fail(
            "built app needs a nonempty Contents/Resources/AppIcon.icns "
            "or Contents/Resources/Assets.car containing AppIcon"
        )
    plist_path = bundle / "Contents" / "Info.plist"
    if not plist_path.is_file():
        fail(f"missing {plist_path}")
    try:
        with plist_path.open("rb") as handle:
            info = plistlib.load(handle)
    except (OSError, plistlib.InvalidFileException, ValueError) as exc:
        fail(f"cannot read Info.plist: {exc}")
    if not isinstance(info, dict):
        fail("Info.plist is not a dictionary")
    icon_name = info.get("CFBundleIconName")
    icon_file = info.get("CFBundleIconFile")
    if identifies_app_icon(icon_name) or identifies_app_icon(icon_file):
        return
    fail(
        "Info.plist CFBundleIconName and CFBundleIconFile do not identify AppIcon "
        f"(CFBundleIconName={icon_name!r}, CFBundleIconFile={icon_file!r})"
    )


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        description="Check the MPEG Stream Edit app icon catalog and an optional built app."
    )
    parser.add_argument(
        "--app",
        metavar="PATH",
        help="built .app bundle to check for AppIcon in Resources and Info.plist",
    )
    args = parser.parse_args(argv)
    try:
        check_catalog()
        check_project()
        if args.app:
            check_app(Path(args.app))
    except IconCheckError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    if args.app:
        print(f"ok: AppIcon catalog wired; {args.app} identifies AppIcon")
    else:
        print("ok: AppIcon catalog has 10 macOS slots and is wired in the Xcode project")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
