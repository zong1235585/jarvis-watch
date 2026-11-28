"""Apply the standalone watch signer to Fairway's pinned GroupFix source."""

import argparse
import hashlib
from pathlib import Path


def apply(store: Path) -> None:
    overlay = Path(__file__).resolve().parent
    sidesign = store / "Dependencies" / "SideSign"
    upstream = sidesign / "Sources" / "Models" / "WatchBundleSupport.swift"
    original = upstream.read_text(encoding="utf-8")
    signature = "name: String, team: Team, session: Session) async throws -> ProvisioningProfile"
    failure = '            catch { throw WatchSupportError.invalid("FWDIAG_WATCH_APPID_ADD:'
    changed_signature = signature.replace("session: Session)", "session: Session, distinguishIDConflict: Bool = false)")
    conflict = """            catch ServerError.underlyingError(let code, _) where distinguishIDConflict && code == DeveloperPortalResultCodes.bundleIdentifierUnavailable {
                throw DeveloperPortalError.bundleIdentifierUnavailable(cause: "The requested watchOS Bundle ID is already registered.")
            }
"""
    # Only propagate the known addAppID result, and only to the new caller.
    baseline = original.replace(changed_signature, signature).replace(conflict, "")
    if hashlib.sha256(baseline.encode()).hexdigest() != "a12207a97066148f665ce7df2fe57363c6db979fb8809eda08a742af6c71ee29":
        raise SystemExit("Unrecognized WatchBundleSupport.swift. Apply the pinned Fairway overlays first.")
    updated = baseline.replace(signature, changed_signature).replace(failure, conflict + failure)
    if updated.count(changed_signature) != 1 or updated.count(conflict) != 1 or original not in (baseline, updated):
        raise SystemExit("Unexpected Watch profile registration implementation.")
    files = {
        overlay / "StandaloneWatchPayload.swift": sidesign / "Sources" / "Models" / "StandaloneWatchPayload.swift",
        overlay / "StandaloneWatchPayloadTests.swift": sidesign / "Tests" / "SideSignTests" / "StandaloneWatchPayloadTests.swift",
        overlay / "StandaloneWatchSigner.swift": store / "SideStore" / "Core" / "StandaloneWatchSigner.swift",
    }
    copies = {dst: src.read_bytes() for src, dst in files.items()}
    for target, data in copies.items():
        if not target.parent.is_dir() or (target.exists() and target.read_bytes() != data):
            raise SystemExit(f"Unexpected overlay destination: {target}")
    upstream.write_text(updated, encoding="utf-8", newline="\n")
    for target, data in copies.items():
        target.write_bytes(data)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sidestore", type=Path)
    apply(parser.parse_args().sidestore.resolve())
