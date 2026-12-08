"""Run the production C++ domain-filter cases through Python test discovery."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class PrivacyRulesTests(unittest.TestCase):
    def test_production_domain_rules(self):
        compiler = shutil.which("c++") or shutil.which("g++") or shutil.which("clang++")
        self.assertIsNotNone(compiler, "A C++ compiler (c++, g++ or clang++) is required")
        with tempfile.TemporaryDirectory() as temporary:
            binary = Path(temporary) / "privacy-rules-test"
            subprocess.run(
                [
                    compiler,
                    "-std=c++17",
                    "-Wall",
                    "-Wextra",
                    "-Werror",
                    "-Icrates",
                    "scripts/test_privacy_rules.cpp",
                    "-o",
                    str(binary),
                ],
                cwd=ROOT,
                check=True,
            )
            subprocess.run([str(binary)], check=True)


if __name__ == "__main__":
    unittest.main()
