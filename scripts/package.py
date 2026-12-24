#!/usr/bin/env python3
"""Package the locally built ARM64 Valora binary; no third-party downloads."""
from __future__ import annotations

from pathlib import Path
from contextlib import contextmanager, suppress
import argparse
import base64
import datetime
import fcntl
import hashlib
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]

sys.path.insert(0, str(Path(__file__).resolve().parent))
import package_args  # noqa: E402  (local helper, no third-party code)

# Fixed local identity (Calmon SIGNING.md model). The private key lives only in
# this Mac's login keychain; the repository never receives it. Missing identity
# is a hard failure: a silent ad-hoc fallback would bring back the cdhash-based
# TCC identity and re-prompt on every upgrade.
SIGNING_IDENTITY = "Valora Self-Signed"


def _codesign(args: list[str]) -> str:
    result = subprocess.run(["codesign"] + args, capture_output=True, text=True, check=True)
    return (result.stdout or "") + (result.stderr or "")


def require_signing_identity() -> tuple[str, str, str]:
    valid = subprocess.run(["security", "find-identity", "-v", "-p", "codesigning"],
                           capture_output=True, text=True)
    valid_text = (valid.stdout or "") + (valid.stderr or "")
    match = re.search(r'\b([0-9A-F]{40})\b\s+"' + re.escape(SIGNING_IDENTITY) + r'"', valid_text)
    if valid.returncode != 0 or not match:
        every = subprocess.run(["security", "find-identity", "-p", "codesigning"],
                               capture_output=True, text=True)
        every_text = (every.stdout or "") + (every.stderr or "")
        if f'"{SIGNING_IDENTITY}"' in every_text:
            raise SystemExit(
                f"Signing identity {SIGNING_IDENTITY!r} exists but is not valid: "
                "the certificate is untrusted or its private key is missing. "
                "Do not fall back to ad-hoc; repair the local identity first.")
        raise SystemExit(
            f"Missing code-signing identity {SIGNING_IDENTITY!r}. Create/import the "
            "fixed local certificate and private key (see docs/reports/v0109). "
            "Refusing to package with an ad-hoc signature.")
    sha1 = match.group(1).upper()
    cert = subprocess.run(["security", "find-certificate", "-a", "-c", SIGNING_IDENTITY, "-p",
                           str(Path.home() / "Library/Keychains/login.keychain-db")],
                          capture_output=True, text=True)
    # Old certificates can share the same display name. Record the digest
    # only for the exact public certificate selected by find-identity.
    if cert.returncode == 0:
        for pem in re.findall(r"-----BEGIN CERTIFICATE-----(.*?)-----END CERTIFICATE-----",
                              cert.stdout, re.DOTALL):
            der = base64.b64decode(pem)
            if hashlib.sha1(der).hexdigest().upper() == sha1:
                return SIGNING_IDENTITY, sha1, hashlib.sha256(der).hexdigest().upper()
    raise SystemExit(f"Cannot match the certificate for {SIGNING_IDENTITY!r}.")


def designated_requirement(path: Path) -> str:
    output = _codesign(["-d", "-r-", str(path)])
    marker = "designated =>"
    index = output.find(marker)
    if index < 0:
        return ""
    return output[index + len(marker):].strip().splitlines()[0].strip()


def signing_authorities(path: Path) -> list[str]:
    output = _codesign(["-dv", "--verbose=4", str(path)])
    return [line.split("=", 1)[1].strip()
            for line in output.splitlines() if line.startswith("Authority=")]


def require_empty_output(directory: Path, fd: int) -> None:
    if not os.path.samestat(os.fstat(fd), directory.lstat()) or os.listdir(fd):
        raise SystemExit(f"Output changed or is not empty: {directory}. Choose a new directory.")


def validate_destination(output: Path) -> Path:
    if output.is_symlink():
        raise SystemExit(f"Refusing symbolic link as output: {output}")
    destination = output.resolve()
    normalized = Path(str(destination).casefold())
    if normalized.is_relative_to("/applications") or any(s.endswith(".app") for s in normalized.parts):
        raise SystemExit(f"Refusing to package inside an application or /Applications: {destination}")
    # Staging inside a tree about to be copied could copy the app into itself.
    for tree in ("Resources", "Sources/Valora/Resources", ".build/media-adapter", "vendor/mediaremote-adapter"):
        if normalized.is_relative_to(str((ROOT / tree).resolve()).casefold()):
            raise SystemExit(f"Output overlaps package inputs: {destination}")
    return destination


@contextmanager
def staging_directory(output: Path | None):
    """Reserve a fresh or empty folder and publish the app and manifest together."""
    if output is None:
        destination = Path(tempfile.mkdtemp(prefix="valora-candidate-", dir="/private/tmp"))
        created = True
    else:
        destination = validate_destination(output)
        try:
            destination.mkdir(parents=True)
            created = True
        except FileExistsError:
            if not destination.is_dir():
                raise SystemExit(f"Output is not a directory: {destination}")
            created = False

    fd = os.open(destination, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    locked = False
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            locked = True
        except BlockingIOError:
            raise SystemExit(f"Output already reserved by another build: {destination}")
        require_empty_output(destination, fd)
        with tempfile.TemporaryDirectory(prefix=".valora-stage-", dir=destination.parent) as temp:
            payload = Path(temp) / "candidate"
            payload.mkdir(mode=os.fstat(fd).st_mode & 0o777)
            yield payload, destination, fd
            require_empty_output(destination, fd)
            # POSIX rename cannot replace a directory containing any files,
            # including an app, a previous manifest or a dangling symlink.
            payload.rename(destination)
    finally:
        if created and locked:
            # On failure only remove our own still-empty reservation.
            with suppress(OSError):
                if os.path.samestat(os.fstat(fd), destination.lstat()):
                    destination.rmdir()
        os.close(fd)


def architecture(binary: Path) -> str:
    arch = subprocess.check_output(["lipo", "-archs", str(binary)], text=True).strip()
    if arch != "arm64":
        raise SystemExit(f"Expected ARM64 only for {binary}, found {arch}")
    return arch


def inspect_release(binary: Path) -> dict:
    """Inspect the staged Mach-O without launching it or trusting the shell environment."""
    arch = architecture(binary)
    symbols = subprocess.check_output(["xcrun", "nm", "-Uj", str(binary)], text=True)
    # NativeLyricsRowView also exists in Debug. The desktop host requires
    # VALORA_LYRICS_EXPERIMENT, and the QA implementations require VALORA_DEVELOPMENT.
    qa_types = ("MusicPresentationVerification", "CalendarParityVerification",
                "LockCardPreviewController", "MenuBarMemoryAudit")
    if any(name in symbols for name in qa_types):
        raise SystemExit("Development code detected. Package the Release executable only.")
    native_types = ("ExperimentalDesktopLyricsView", "NativeLyricsRowView")
    if not all(name in symbols for name in native_types):
        raise SystemExit("Cannot verify native lyrics. Rebuild with VALORA_LYRICS_EXPERIMENT=1.")
    return {
        "architecture": arch,
        "lyrics_backend": "native",
        "lyrics_backend_evidence": list(native_types),
        "build_input_sha256": hashlib.sha256(binary.read_bytes()).hexdigest(),
    }


def validate_resources(resources: Path, framework: Path, entitlements: Path) -> None:
    movies = list((resources / "AirPods").glob("*.mp4"))
    if not movies:
        raise SystemExit("Missing AirPods movies")
    required = movies + [resources / name for name in (
        "AppIcon.icns", "MenuBarIcon.png", "MenuBarIcon@2x.png", "MenuBarIcon@3x.png",
        "ChatGPTMark.png", "MediaRemote/mediaremote-adapter.pl", "MediaRemote/LICENSE")]
    required += [resources / "Sounds" / name for name in ("low-battery.caf", "lock.caf", "unlock.caf")]
    required += [resources / "SolarTerms" / f"{year}.json" for year in (2025, 2026, 2027)]
    required += [framework / "Resources/Info.plist", framework / "MediaRemoteAdapter", entitlements]
    for path in required:
        if not path.is_file() or not path.stat().st_size:
            raise SystemExit(f"Missing or empty package input: {path}")
    if plistlib.loads(entitlements.read_bytes()).get("com.apple.security.personal-information.calendars") is not True:
        raise SystemExit("Signing entitlements must include calendar access")
    architecture(framework / "MediaRemoteAdapter")
    adapter = resources / "MediaRemote"
    provenance = json.loads((adapter / "provenance.json").read_text())
    for key, path in (("binary_sha256", framework / "MediaRemoteAdapter"),
                      ("license_sha256", adapter / "LICENSE")):
        if provenance.get(key) != hashlib.sha256(path.read_bytes()).hexdigest():
            raise SystemExit(f"MediaRemote provenance mismatch for {path.name}")


def sign_code(path: Path, identity: str, entitlements: Path | None = None) -> None:
    command = ["codesign", "--force", "--sign", identity, "--options", "runtime", "--timestamp=none"]
    if entitlements is not None:
        command += ["--entitlements", str(entitlements)]
    subprocess.run(command + [str(path)], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(path)], check=True)


def verify_identity(path: Path, sha1: str) -> tuple[str, list[str]]:
    requirement = designated_requirement(path)
    authorities = signing_authorities(path)
    if (f'certificate leaf = H"{sha1}"'.lower() not in requirement.lower()
            or 'cdhash' in requirement.lower() or SIGNING_IDENTITY not in authorities):
        raise SystemExit(f"Unexpected signing identity for {path.name}: {requirement!r}")
    return requirement, authorities


def signed_entitlements(app: Path) -> dict:
    signed_output = _codesign(["-d", "--entitlements", ":-", str(app)])
    start = signed_output.find('<?xml')
    end = signed_output.find('</plist>')
    if start < 0 or end < start:
        raise SystemExit("Missing entitlements in app signature")
    signed_plist = plistlib.loads(signed_output[start:end + len('</plist>')].encode())
    if not isinstance(signed_plist, dict) or signed_plist.get('com.apple.security.personal-information.calendars') is not True:
        raise SystemExit('Signed app is missing com.apple.security.personal-information.calendars')
    return signed_plist


def assemble(args: argparse.Namespace, dist: Path, destination: Path, fd: int,
             state_dir: Path | None) -> None:
    binary = args.binary.resolve()
    app = dist / 'Valora.app'
    contents = app / 'Contents'
    exe = contents / 'MacOS'
    resources = contents / 'Resources'
    frameworks = contents / 'Frameworks'
    exe.mkdir(parents=True)
    resources.mkdir()
    frameworks.mkdir()

    shutil.copyfile(binary, exe / 'Valora')
    (exe / 'Valora').chmod(0o755)
    verified = inspect_release(exe / 'Valora')

    # Confirmed user-supplied icon set. The light .icns is the effective bundle
    # icon; the complete light/dark PNG/iconset/icns originals stay in
    # Resources/AppIcons for traceability. No automatic appearance switching.
    icon_source = ROOT / 'Resources/AppIcons/light/Velora-light.icns'
    if not icon_source.exists():
        raise SystemExit('Missing confirmed light icon: ' + str(icon_source))
    shutil.copy2(icon_source, resources / 'AppIcon.icns')

    # Borderless template ribbon V; app icon remains the color .icns.
    menubar_icon_source = ROOT / 'Resources/MenuBarIcon-User-v11/MenuBarIcon.png'
    for name in ['MenuBarIcon.png', 'MenuBarIcon@2x.png', 'MenuBarIcon@3x.png']:
        source = menubar_icon_source.parent / name
        if not source.is_file():
            raise SystemExit('Missing menu-bar PNG: ' + str(source))
        shutil.copy2(source, resources / name)

    # Connectivity movies and alert sound: copied as a narrow payload, not the
    # archived project's whole resource directory.
    airpods_source = ROOT / 'Resources/AirPods'
    if not airpods_source.is_dir():
        raise SystemExit('Missing connectivity movie directory: ' + str(airpods_source))
    airpods_resources = resources / 'AirPods'
    shutil.copytree(airpods_source, airpods_resources)
    sounds_source = ROOT / 'Resources/Sounds'
    if not sounds_source.is_dir():
        raise SystemExit('Missing sound resources: ' + str(sounds_source))
    sounds_resources = resources / 'Sounds'
    shutil.copytree(sounds_source, sounds_resources)

    # Calmon solar-term data is a versioned static calendrical resource. It is
    # copied as a plain directory rather than embedded in the SwiftPM bundle.
    solar_terms_source = ROOT / 'Sources/Valora/Resources/SolarTerms'
    if not solar_terms_source.is_dir():
        raise SystemExit('Missing SolarTerms resources: ' + str(solar_terms_source))
    shutil.copytree(solar_terms_source, resources / 'SolarTerms')

    # Third-party notices retained outside the app UI.
    licenses_source = ROOT / 'Resources/Licenses'
    if licenses_source.is_dir():
        shutil.copytree(licenses_source, resources / 'Licenses')

    shutil.copy2(ROOT / 'Sources/Valora/Resources/Notch/ChatGPTMark.png', resources / 'ChatGPTMark.png')
    # Resources are installed directly in the app bundle. Do not copy any stale
    # resource bundle left over from an earlier build.
    adapter = resources / 'MediaRemote'
    adapter.mkdir()
    shutil.copy2(ROOT / 'vendor/mediaremote-adapter/bin/mediaremote-adapter.pl', adapter / 'mediaremote-adapter.pl')
    shutil.copy2(ROOT / 'vendor/mediaremote-adapter/LICENSE', adapter / 'LICENSE')
    shutil.copy2(ROOT / '.build/media-adapter/provenance.json', adapter / 'provenance.json')
    shutil.copytree(ROOT / '.build/media-adapter/MediaRemoteAdapter.framework',
                    frameworks / 'MediaRemoteAdapter.framework')

    framework = frameworks / 'MediaRemoteAdapter.framework'
    entitlements_source = ROOT / 'Resources/Valora.entitlements'
    validate_resources(resources, framework, entitlements_source)
    signing_identity, signing_sha1, signing_cert_sha256 = require_signing_identity()
    # Finish every step independent of CFBundleVersion before reserving a number.
    sign_code(framework, signing_sha1)
    framework_requirement, framework_authorities = verify_identity(framework, signing_sha1)
    require_empty_output(destination, fd)
    _, build_number = package_args.resolve(args, state_dir=state_dir)
    info = {
        'CFBundleIdentifier': 'com.wangqing.valora',
        'CFBundleExecutable': 'Valora',
        'CFBundleName': 'Valora',
        'CFBundleDisplayName': 'Valora',
        'CFBundlePackageType': 'APPL',
        'CFBundleShortVersionString': args.version,
        'CFBundleVersion': build_number,
        'LSMinimumSystemVersion': '27.0',
        'LSUIElement': True,
        'NSHighResolutionCapable': True,
        # IOBluetooth reads connected accessories to show connection/battery
        # notifications; the key is required by macOS Bluetooth access control.
        'NSBluetoothAlwaysUsageDescription': 'Valora 需要访问蓝牙以检测已连接的 AirPods 并显示连接和电量提示。',
        'NSCalendarsFullAccessUsageDescription': '用于读取日历中的节假日与休班信息。',
        'CFBundleIconFile': 'AppIcon',
    }
    if args.lock_diagnostic_path:
        info['LSEnvironment'] = {'VALORA_NOTCH_DIAGNOSTIC': args.lock_diagnostic_path}
    (contents / 'Info.plist').write_bytes(plistlib.dumps(info))

    sign_code(app, signing_sha1, entitlements_source)
    app_requirement, _ = verify_identity(app, signing_sha1)
    signed_plist = signed_entitlements(app)
    display_output = _codesign(['-d', '--verbose=2', str(app)])
    (dist / 'build-verification.json').write_text(json.dumps({
        **verified,
        'version': info['CFBundleShortVersionString'],
        'build': info['CFBundleVersion'],
        'build_input': str(binary),
        'built_at': datetime.datetime.now(datetime.timezone.utc).isoformat(),
        'binary_sha256': hashlib.sha256((exe / 'Valora').read_bytes()).hexdigest(),
        'icon_source': str(icon_source),
        'icon_source_sha256': hashlib.sha256(icon_source.read_bytes()).hexdigest(),
        'icon_resource_sha256': hashlib.sha256((resources / 'AppIcon.icns').read_bytes()).hexdigest(),
        'menubar_icon_source': str(menubar_icon_source),
        'menubar_icon_source_sha256': hashlib.sha256(menubar_icon_source.read_bytes()).hexdigest(),
        'menubar_icon_resource_sha256': hashlib.sha256((resources / 'MenuBarIcon.png').read_bytes()).hexdigest(),
        'connectivity_resources': {
            'airpods_movies': sorted(p.name for p in airpods_resources.glob('*.mp4')),
            'airpods_source': str(airpods_source),
            'airpods_source_sha256': {
                p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                for p in sorted(airpods_source.glob('*.mp4'))
            },
            'low_battery_sound': 'Sounds/low-battery.caf',
            'low_battery_source': str(sounds_source / 'low-battery.caf'),
            'low_battery_sha256': hashlib.sha256((sounds_source / 'low-battery.caf').read_bytes()).hexdigest(),
            'lock_sound': 'Sounds/lock.caf',
            'lock_source': str(sounds_source / 'lock.caf'),
            'lock_sha256': hashlib.sha256((sounds_source / 'lock.caf').read_bytes()).hexdigest(),
            'unlock_sound': 'Sounds/unlock.caf',
            'unlock_source': str(sounds_source / 'unlock.caf'),
            'unlock_sha256': hashlib.sha256((sounds_source / 'unlock.caf').read_bytes()).hexdigest()
        },
        'bluetooth_usage_description_key': 'NSBluetoothAlwaysUsageDescription',
        'bluetooth_usage_description_present': bool(info.get('NSBluetoothAlwaysUsageDescription')),
        'audio_capture_usage_description_present': False,
        'live_audio_tap_source_present': (ROOT / 'Sources/Valora/AudioTap.swift').exists(),
        'unexpected_resource_dirs_in_app': sorted(
            p.name for p in resources.iterdir() if p.is_dir() and p.name not in {'AirPods', 'Licenses', 'MediaRemote', 'SolarTerms', 'Sounds'}
        ),
        'swiftpm_resource_bundles_in_app': sorted(p.name for p in resources.glob('*.bundle')),
        'solar_terms_source': str(solar_terms_source),
        'solar_terms_source_sha256': {
            p.name: hashlib.sha256(p.read_bytes()).hexdigest()
            for p in sorted(solar_terms_source.glob('*.json'))
        },
        'calendars_usage_description_key': 'NSCalendarsFullAccessUsageDescription',
        'calendars_usage_description_present': bool(info.get('NSCalendarsFullAccessUsageDescription')),
        'entitlements_source': str(entitlements_source),
        'entitlements_source_sha256': hashlib.sha256(entitlements_source.read_bytes()).hexdigest(),
        'calendars_entitlement_present_in_signed_app': signed_plist.get('com.apple.security.personal-information.calendars') is True,
        'signed_entitlements_sha256': hashlib.sha256(
            plistlib.dumps(signed_plist, sort_keys=True)).hexdigest(),
        'codesign_runtime_flag_present': 'runtime' in display_output.lower(),
        'signing_identity': signing_identity,
        'signing_certificate_sha1': signing_sha1,
        'signing_certificate_sha256': signing_cert_sha256,
        'designated_requirement': app_requirement,
        'framework_signing_identity': framework_authorities[0],
        'framework_designated_requirement': framework_requirement,
        'framework_binary_sha256': hashlib.sha256(
            (framework / 'MediaRemoteAdapter').read_bytes()).hexdigest(),
        'framework_adhoc_signed': 'Signature=adhoc' in _codesign(['-dv', str(framework)]),
        'icon_info_key': info['CFBundleIconFile'],
        'bundle_id': info['CFBundleIdentifier'],
        'adhoc_signed': 'Signature=adhoc' in display_output,
        'notarized': False,
        'source_rebuilt': True,
    }, indent=2, sort_keys=True))


def package(argv: list[str], *, state_dir: Path | None = None) -> Path:
    args = package_args.parse(argv)
    if not args.binary.is_file() or not os.access(args.binary, os.X_OK):
        raise SystemExit(f"Expected a built Valora executable: {args.binary}")
    with staging_directory(args.output_dir) as (dist, destination, fd):
        assemble(args, dist, destination, fd, state_dir)
    return destination / "Valora.app"


if __name__ == "__main__":
    try:
        print(package(sys.argv[1:]))
    except (OSError, subprocess.CalledProcessError, plistlib.InvalidFileException, ValueError) as error:
        raise SystemExit(f"Packaging failed: {error}")
