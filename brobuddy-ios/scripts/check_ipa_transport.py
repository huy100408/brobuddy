"""Check the shipped IPA's transport and App Review-sensitive resources.

ATS policy (tightened for App Review): no arbitrary loads; plain HTTP only to the local
network (NSAllowsLocalNetworking) and Tailscale MagicDNS (*.ts.net) for the optional
computer link. The bundled terms must be the iPhone copy (no prices or bank transfers).
"""
import plistlib
import sys
import zipfile

FORBIDDEN_TERMS = ("bank transfer", "payment records", "vietqr", "300.000")


def check_ats(info):
    ats = info.get("NSAppTransportSecurity", {})
    assert not ats.get("NSAllowsArbitraryLoads"), "NSAllowsArbitraryLoads must stay off (App Review)"
    assert ats.get("NSAllowsLocalNetworking") is True, "LAN pairing needs NSAllowsLocalNetworking"
    tsnet = ats.get("NSExceptionDomains", {}).get("ts.net", {})
    assert tsnet.get("NSExceptionAllowsInsecureHTTPLoads") and tsnet.get("NSIncludesSubdomains"), \
        "Tailscale pairing needs the ts.net HTTP exception"


def check_terms(text):
    low = text.lower()
    hits = [w for w in FORBIDDEN_TERMS if w in low]
    assert not hits, f"bundled terms.md is the desktop copy (found {hits}); ship iOSOnly/terms.md"


if __name__ == "__main__":
    with zipfile.ZipFile(sys.argv[1]) as archive:
        names = archive.namelist()
        plists = [n for n in names if n.startswith("Payload/") and n.count("/") == 2 and n.endswith(".app/Info.plist")]
        assert len(plists) == 1, "Expected one app Info.plist"
        info = plistlib.loads(archive.read(plists[0]))
        check_ats(info)
        app = plists[0].rsplit("/", 1)[0]
        check_terms(archive.read(f"{app}/terms.md").decode("utf-8"))
        assert not any(n.endswith("momo_vietqr.jpg") for n in names), "payment QR image must not ship on iPhone"
        print(f"IPA transport and resource check passed (build {info['CFBundleVersion']}).")
