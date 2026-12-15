#!/usr/bin/env python3
"""Exercise package.py with tiny fixtures, a private counter and no signing key."""
from __future__ import annotations

from contextlib import redirect_stderr
from hashlib import sha1, sha256
from pathlib import Path
from unittest import TestCase, main
from unittest.mock import patch
import io
import json
import plistlib
import subprocess
import tempfile

import package
import package_args


class BuildEntryTests(TestCase):
    def test_build_script_selects_native_and_rejects_conflicting_flags_before_tools_run(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            script = root / "scripts/build.sh"
            script.parent.mkdir()
            script.write_bytes(Path(__file__).with_name("build.sh").read_bytes())
            for name in ("swift", "python3"):
                tool = root / name
                tool.write_text('#!/bin/zsh\nprint -r -- "$VALORA_LYRICS_EXPERIMENT $*" >> "$TRACE"\n'
                                'if [[ "$*" == *--show-bin-path* ]]; then print /fake; fi\n')
                tool.chmod(0o755)
            for flag in (None, "1", "0", ""):
                trace = root / f"trace-{flag}"
                env = {"PATH": f"{root}:/usr/bin:/bin", "TRACE": str(trace)}
                if flag is not None:
                    env["VALORA_LYRICS_EXPERIMENT"] = flag
                result = subprocess.run(["/bin/zsh", "-f", str(script), "--output-dir", "candidate"],
                                        env=env, capture_output=True, text=True)
                if flag in (None, "1"):
                    self.assertEqual(result.returncode, 0, result.stderr)
                    calls = trace.read_text().splitlines()
                    self.assertEqual(len(calls), 4)
                    self.assertTrue(all(line.startswith("1 ") for line in calls))
                    self.assertIn("--binary /fake/Valora --output-dir candidate", calls[-1])
                else:
                    self.assertEqual(result.returncode, 2)
                    self.assertFalse(trace.exists())


class PackageSafetyTests(TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.state = self.root / "counter"
        self.output = self.root / "delivery"
        self.binary = self.file("Valora")
        self.binary.chmod(0o755)
        self.seed_resources()
        self.symbols = "ExperimentalDesktopLyricsView\nNativeLyricsRowView\n"
        self.arch = "arm64"
        self.sha1 = sha1(b"fixture").hexdigest().upper()
        self.signed = []
        self.stub(package, "ROOT", self.root)
        # Replace the packager's tools only. The actual build_number.py runs
        # against a private directory, guarded even if an argument is dropped.
        tools = self.stub(package, "subprocess")
        tools.check_output.side_effect = self.inspect
        tools.run.side_effect = self.run_tool
        allocate = package_args.allocate

        def private_allocate(state_dir=None):
            self.assertEqual(state_dir, self.state)
            return allocate(state_dir)

        self.allocate = self.stub(package_args, "allocate", side_effect=private_allocate)

    def stub(self, obj, attribute, *args, **kwargs):
        patcher = patch.object(obj, attribute, *args, **kwargs)
        self.addCleanup(patcher.stop)
        return patcher.start()

    def file(self, name, content=b"fixture"):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
        return path

    def seed_resources(self):
        self.app_icon = self.file("Resources/AppIcons/Listener/Valora-Listener-Ivory.icns", b"listener-ivory")
        self.menu_icons = []
        for scale in ("", "@2x", "@3x"):
            self.menu_icons.append(self.file(f"Resources/MenuBarIcon-Listener/MenuBarIcon{scale}.png",
                                             f"listener-tilt{scale}".encode()))
        self.file("Resources/AirPods/device.mp4")
        for name in ("lock", "unlock", "low-battery"):
            self.file(f"Resources/Sounds/{name}.caf")
        for year in (2025, 2026, 2027):
            self.file(f"Sources/Valora/Resources/SolarTerms/{year}.json", b'{}')
        self.file("Sources/Valora/Resources/Notch/ChatGPTMark.png")
        self.file("vendor/mediaremote-adapter/bin/mediaremote-adapter.pl")
        self.file("vendor/mediaremote-adapter/LICENSE")
        self.entitlements = plistlib.dumps({"com.apple.security.personal-information.calendars": True})
        self.file("Resources/Valora.entitlements", self.entitlements)
        framework = ".build/media-adapter/MediaRemoteAdapter.framework/"
        self.file(framework + "MediaRemoteAdapter")
        self.file(framework + "Resources/Info.plist", plistlib.dumps({}))
        digest = sha256(b"fixture").hexdigest()
        self.file(".build/media-adapter/provenance.json",
                  json.dumps({"binary_sha256": digest, "license_sha256": digest}).encode())

    def inspect(self, command, **kwargs):
        self.assertTrue(Path(command[-1]).is_file())
        if command[0] == "lipo":
            return self.arch
        self.assertEqual(command[:2], ["xcrun", "nm"])
        return self.symbols

    def run_tool(self, command, **kwargs):
        output = ""
        if command[:2] == ["security", "find-identity"]:
            output = f'{self.sha1} "{package.SIGNING_IDENTITY}"'
        elif command[:2] == ["security", "find-certificate"]:
            output = ("-----BEGIN CERTIFICATE-----\nb2xk\n-----END CERTIFICATE-----\n"
                      "-----BEGIN CERTIFICATE-----\nZml4dHVyZQ==\n-----END CERTIFICATE-----\n")
        else:
            self.assertEqual(command[0], "codesign")
            target = Path(command[-1])
            if "--sign" in command:
                self.assertEqual(command[command.index("--sign") + 1], self.sha1)
                self.signed.append(target.name)
                if target.name == "Valora.app":
                    self.assertFalse((self.output / "Valora.app").exists())
                    (target / "Contents/MacOS/Valora").write_bytes(b"signed fixture")
            elif "-r-" in command:
                output = f'designated => certificate leaf = H"{self.sha1}"'
            elif "--entitlements" in command:
                output = self.entitlements.decode()
            elif "--verify" not in command:
                output = f"Authority={package.SIGNING_IDENTITY}\nflags=runtime"
        return subprocess.CompletedProcess(command, 0, stdout=output, stderr="")

    def build(self, *extra):
        return package.package(["--binary", str(self.binary), "--output-dir", str(self.output),
                                *extra], state_dir=self.state)

    def tearDown(self):
        self.assertEqual(list(self.root.glob(".valora-stage-*")), [])

    def test_existing_app_manifest_and_other_files_are_untouched(self):
        for i, name in enumerate(("Valora.app/Contents/Info.plist", "build-verification.json", "notes")):
            with self.subTest(name=name):
                self.output = self.root / f"output-{i}"
                sentinel = self.file(self.output / name, b"must survive")
                with self.assertRaises(SystemExit):
                    self.build()
                self.assertEqual(sentinel.read_bytes(), b"must survive")
        self.allocate.assert_not_called()

    def test_dangling_app_link_is_not_replaced(self):
        self.output.mkdir()
        link = self.output / "Valora.app"
        link.symlink_to(self.root / "unrelated")
        with self.assertRaises(SystemExit):
            self.build()
        self.assertTrue(link.is_symlink())
        self.allocate.assert_not_called()

    def test_output_symlink_is_rejected_even_when_dangling(self):
        target = self.root / "target"
        self.output.symlink_to(target)
        for exists in (False, True):
            if exists:
                target.mkdir()
            with self.assertRaises(SystemExit):
                self.build()
            self.assertEqual(target.exists(), exists)
            self.assertTrue(self.output.is_symlink())
        self.allocate.assert_not_called()

    def test_rejects_directory_inside_an_existing_application(self):
        self.output = self.root / "Old.app/Contents/nested"
        with self.assertRaises(SystemExit):
            self.build()
        self.assertFalse(self.output.exists())
        self.allocate.assert_not_called()

    def test_invalid_arguments_never_allocate(self):
        for extra in (["--version", "2.beta"], ["--binary=x"], ["--bin", "x"], ["--build=1"]):
            with self.subTest(extra=extra), redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                self.build(*extra)
        self.allocate.assert_not_called()

    def test_output_cannot_overlap_a_copied_resource_tree(self):
        self.output = self.root / "Resources/AirPods/child"
        with self.assertRaisesRegex(SystemExit, "overlaps"):
            self.build()
        self.assertFalse(self.output.exists())
        self.allocate.assert_not_called()

    def test_missing_listener_does_not_fall_back_to_legacy_icon(self):
        self.app_icon.unlink()
        self.file("Resources/AppIcons/light/Velora-light.icns")
        with self.assertRaisesRegex(SystemExit, "Missing app icon"):
            self.build()
        self.assertEqual(self.signed, [])
        self.allocate.assert_not_called()

    def test_zero_length_menu_icon_fails_before_signing(self):
        self.menu_icons[1].write_bytes(b"")
        with self.assertRaisesRegex(SystemExit, "empty package input"):
            self.build()
        self.assertEqual(self.signed, [])
        self.allocate.assert_not_called()

    def test_same_name_certificate_with_different_fingerprint_is_not_accepted(self):
        self.sha1 = "B" * 40
        with self.assertRaisesRegex(SystemExit, "Cannot match"):
            self.build()
        self.assertEqual(self.signed, [])
        self.allocate.assert_not_called()

    def test_missing_binary_or_resource_fails_before_signing(self):
        self.binary = self.root / "missing"
        with self.assertRaises(SystemExit):
            self.build()
        self.binary = self.root / "Valora"
        (self.root / "Resources/Sounds/lock.caf").unlink()
        with self.assertRaises(SystemExit):
            self.build()
        self.assertFalse(self.output.exists())
        self.assertEqual(self.signed, [])
        self.allocate.assert_not_called()

    def test_mismatched_adapter_provenance_fails_before_signing(self):
        self.file("vendor/mediaremote-adapter/LICENSE", b"different")
        with self.assertRaisesRegex(SystemExit, "provenance"):
            self.build()
        self.assertEqual(self.signed, [])
        self.allocate.assert_not_called()

    def test_actual_executable_must_be_native_release_arm64(self):
        for arch, symbols in [("x86_64", self.symbols), ("arm64", self.symbols + "MenuBarMemoryAudit"),
                              ("arm64", "NativeLyricsRowView"), ("arm64", "")]:
            self.arch, self.symbols = arch, symbols
            with self.subTest(arch=arch, symbols=symbols), self.assertRaises(SystemExit):
                self.build()
            self.assertFalse(self.output.exists())
        self.allocate.assert_not_called()

    def test_missing_identity_or_nested_signing_failure_leaves_no_candidate(self):
        with patch.object(package, "require_signing_identity", side_effect=SystemExit("no identity")):
            with self.assertRaises(SystemExit):
                self.build()
        with patch.object(package, "sign_code", side_effect=OSError("framework signing")):
            with self.assertRaises(OSError):
                self.build()
        self.assertFalse(self.output.exists())
        self.allocate.assert_not_called()

    def test_competing_output_reservation_cannot_allocate(self):
        with self.assertRaisesRegex(RuntimeError, "abort"):
            with package.staging_directory(self.output):
                with self.assertRaisesRegex(SystemExit, "reserved"):
                    self.build()
                raise RuntimeError("abort")
        self.allocate.assert_not_called()
        self.assertFalse(self.output.exists())

    def test_late_output_file_is_preserved(self):
        with self.assertRaises(SystemExit):
            with package.staging_directory(self.output) as (staging, _, _):
                (staging / "Valora.app").mkdir()
                (self.output / "notes").write_bytes(b"external")
        self.assertEqual((self.output / "notes").read_bytes(), b"external")
        self.assertFalse((self.output / "Valora.app").exists())

    def test_signing_failure_never_publishes_or_reuses_a_reserved_number(self):
        self.output.mkdir()
        with patch.object(package, "signed_entitlements", side_effect=SystemExit("missing")):
            with self.assertRaises(SystemExit):
                self.build()
        self.assertEqual(list(self.output.iterdir()), [])
        self.build()
        self.assertEqual(json.loads((self.output / "build-verification.json").read_text())["build"], "2")

    def test_precreated_empty_output_gets_matching_app_and_manifest_once(self):
        self.output.mkdir()
        app = self.build("--version", "2.0.2")
        manifest = json.loads((self.output / "build-verification.json").read_text())
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        self.assertEqual(self.signed, ["MediaRemoteAdapter.framework", "Valora.app"])
        self.assertEqual(info["CFBundleVersion"], "1")
        self.assertEqual(info["CFBundleIconFile"], "AppIcon")
        icon = app / "Contents/Resources/AppIcon.icns"
        self.assertEqual(icon.read_bytes(), self.app_icon.read_bytes())
        self.assertEqual(manifest["icon_source"], str(self.app_icon))
        self.assertEqual(manifest["icon_source_sha256"], sha256(icon.read_bytes()).hexdigest())
        self.assertEqual(manifest["icon_resource_sha256"], manifest["icon_source_sha256"])
        for source in self.menu_icons:
            self.assertEqual((icon.parent / source.name).read_bytes(), source.read_bytes())
        self.assertEqual(manifest["menubar_icon_source"], str(self.menu_icons[0]))
        self.assertEqual(manifest["menubar_icon_resource_sha256"], sha256(self.menu_icons[0].read_bytes()).hexdigest())
        self.assertEqual(manifest["build"], info["CFBundleVersion"])
        self.assertEqual(manifest["version"], info["CFBundleShortVersionString"])
        self.assertEqual(manifest["lyrics_backend"], "native")
        self.assertEqual(manifest["signing_certificate_sha256"], sha256(b"fixture").hexdigest().upper())
        self.assertEqual(manifest["architecture"], "arm64")
        self.assertEqual(manifest["build_input_sha256"], sha256(b"fixture").hexdigest())
        self.assertEqual(manifest["binary_sha256"], sha256(b"signed fixture").hexdigest())
        with self.assertRaises(SystemExit):
            self.build()
        self.allocate.assert_called_once_with(self.state)

    def test_default_uses_private_temporary_output_and_cleans_failure(self):
        self.assertIsNone(package_args.parse(["--binary", "input"]).output_dir)
        with self.assertRaises(RuntimeError):
            with package.staging_directory(None) as (_, reserved, _):
                self.assertEqual(reserved.parent, Path("/private/tmp"))
                raise RuntimeError("abort")
        self.assertFalse(reserved.exists())


if __name__ == "__main__":
    main()
