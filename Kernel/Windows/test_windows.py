"""无网络、无浏览器的包装检查，可在 windows-2022 或本地运行。"""
from pathlib import Path
import tempfile
import unittest

import build
import bundle
from zipfile import ZipFile
import verify


class PackageTests(unittest.TestCase):
    def test_layout(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            # 仅构造解析所需的文件头，不把这些占位文件当作真实二进制运行。
            pe = b"MZ".ljust(60, b"\0") + b"\x40\0\0\0PE\0\0\x64\x86"
            for engine, brand in verify.BRANDS.items():
                app = root / "Kernels" / brand
                for name in verify.FILES[engine]:
                    path = app / name
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(pe)
                if engine == "gecko":
                    ini = app / "application.ini"
                    basic = "[App]\nName=IsletGecko\nVersion=162.0.1\n"
                    for suffix in ("", "CodeName=IsletGecko\n"):
                        ini.write_text(basic + suffix)
                        verify.check_layout(app, engine)
                    for bad in (basic + "CodeName=Nightly\n", basic.replace("IsletGecko", "Firefox"),
                                basic.replace("162.0.1", "162.0.2")):
                        ini.write_text(bad)
                        with self.assertRaises(ValueError):
                            verify.check_layout(app, engine)
                    ini.write_text(basic)
                verify.check_layout(app, engine)
                exe = app / verify.FILES[engine][0]
                exe.write_bytes(pe[:-2] + b"\x4c\x01")
                with self.assertRaises(ValueError):
                    verify.check_layout(app, engine)
                exe.write_bytes(pe)
                before = verify.inventory(root)
                (app / verify.FILES[engine][-1]).unlink()
                self.assertNotEqual(before, verify.inventory(root))
                with self.assertRaises(ValueError):
                    verify.check_layout(app, engine)

    def test_bundle_requires_both_browsers(self):
        with tempfile.TemporaryDirectory() as directory:
            report = Path(directory) / "self-test.log"
            lines = ["PASS desktop self-test", "PASS Mihomo HTTP forwarding via loopback",
                     "PASS isolated launch and stop Edge", "PASS isolated launch and stop Firefox"]
            for brand in verify.BRANDS.values():
                # 系统浏览器已通过也不能替代任一个自编译内核。
                report.write_text("\n".join(lines), encoding="utf-8")
                with self.assertRaises(ValueError):
                    bundle.require_launch(report)
                lines.append("PASS isolated launch and stop " + brand)
            report.write_text("\n".join(lines), encoding="utf-8")
            bundle.require_launch(report)

    def test_manager_conflicts(self):
        with tempfile.TemporaryDirectory() as directory:
            archive = Path(directory) / "manager.zip"
            with ZipFile(archive, "w") as z:
                for part in ("Islet.exe", "Islet.pri", "App.xbf", "mihomo.exe", "KernelFeed.pub",
                             "bridge/IsletBridge.exe", "bridge/swiftCore.dll"):
                    z.writestr("Islet/" + part, b"test")
            original = bundle.digest(archive)
            bundle.check_manager(archive, original)
            with ZipFile(archive, "a") as z:
                z.writestr("Islet/Kernels/IsletChromium/chrome.exe", b"test")
            for value in (original, bundle.digest(archive)):
                with self.assertRaises(ValueError):
                    bundle.check_manager(archive, value)

    def test_pins(self):
        self.assertEqual(len(bytes.fromhex(build.SHA512)), 64)
        self.assertEqual(len(bytes.fromhex(build.REV)), 20)
        for engine in verify.BRANDS:
            patch = (build.HERE / (engine + ".patch")).read_text(encoding="utf-8")
            self.assertIn(verify.BRANDS[engine], patch)


if __name__ == "__main__":
    unittest.main()
