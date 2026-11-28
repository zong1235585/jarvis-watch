"""Add the standalone sign/export screen to the Fairway-patched SideStore tree."""
from pathlib import Path
import shutil
import sys


def apply(store: Path) -> None:
    target = store / "SideStore"
    menu = target / "Views/Settings/Advanced/DeveloperServices/DeveloperServicesView.swift"
    anchor = '                    NavigationLink("Watch対応", destination: WatchSupportSettingsView())'
    updated = anchor + "\n                    #if os(iOS)\n                    StandaloneWatchSigningLauncher()\n                    #endif"
    text = menu.read_text(encoding="utf-8")
    if text.count(anchor) != 1:
        raise ValueError("Expected Fairway's Watch menu in DeveloperServicesView.swift")
    directory = target / "Views/Settings/StandaloneWatch"
    directory.mkdir(exist_ok=True)
    for name in ("StandaloneWatchArchive.swift", "StandaloneWatchSigningView.swift"):
        shutil.copyfile(Path(__file__).with_name(name), directory / name)
    if updated not in text:
        menu.write_text(text.replace(anchor, updated), encoding="utf-8", newline="\n")


if __name__ == "__main__":
    apply(Path(sys.argv[1]).resolve())
