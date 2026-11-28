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
    changed_signature = signature.replace("session: Session)", "session: Session, distinguishIDConflict: Bool = false, healthKit: Bool = false)")
    conflict = """            catch ServerError.underlyingError(let code, _) where distinguishIDConflict && code == DeveloperPortalResultCodes.bundleIdentifierUnavailable {
                throw DeveloperPortalError.bundleIdentifierUnavailable(cause: "The requested watchOS Bundle ID is already registered.")
            }
"""
    # Only propagate the known addAppID result, and only to the new caller.
    profile_fetch = "        let result: ProfileResponse"
    capability = '''        if healthKit {
            let _: AppIDResponse = try await sendRequest(url: Constants.URLs.updateAppID,
                additionalParameters: ["DTDK_Platform": "watchos", "appIdId": appID.identifier, "HK421J6T7P": true],
                session: session, team: team)
        }
'''
    baseline = original.replace(changed_signature, signature).replace(conflict, "").replace(capability, "")
    if hashlib.sha256(baseline.encode()).hexdigest() != "a12207a97066148f665ce7df2fe57363c6db979fb8809eda08a742af6c71ee29":
        raise SystemExit("Unrecognized WatchBundleSupport.swift. Apply the pinned Fairway overlays first.")
    updated = baseline.replace(signature, changed_signature).replace(failure, conflict + failure).replace(profile_fetch, capability + profile_fetch)
    if updated.count(changed_signature) != 1 or updated.count(conflict) != 1 or updated.count(capability) != 1 or original not in (baseline, updated):
        raise SystemExit("Unexpected Watch profile registration implementation.")
    signer = sidesign / "Sources" / "CodeSigning" / "CodeSignerAPI.swift"
    signer_source = signer.read_text(encoding="utf-8")
    before = "            let applicationEntitlements = app.entitlements"
    after = '''            var applicationEntitlements = app.entitlements
            // The unsigned independent Watch build declares its read intent in its usage description.
            if app.fileURL == appBundle.fileURL, app.infoPlist["WKWatchOnly"] as? Bool == true,
               app.infoPlist["NSHealthShareUsageDescription"] as? String != nil,
               matchedProfile.entitlements["com.apple.developer.healthkit"] as? Bool == true {
                applicationEntitlements["com.apple.developer.healthkit"] = true
            }'''
    clean = signer_source.replace(after, before)
    if clean.count(before) != 1 or hashlib.sha256(clean.encode()).hexdigest() != "4cce7f2dae07ce6dce7088423f6f9c298426226df8794021b6989bdf0f8f5183":
        raise SystemExit("Unexpected signing implementation.")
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
    signer.write_text(clean.replace(before, after), encoding="utf-8", newline="\n")
    for target, data in copies.items():
        target.write_bytes(data)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sidestore", type=Path)
    apply(parser.parse_args().sidestore.resolve())
