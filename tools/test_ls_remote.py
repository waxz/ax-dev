#!/usr/bin/env python3
"""
test_ls_remote.py - tools/ls_remote.py's remote path quoting (no ssh needed): a destination is one safe word of
the remote shell, with a leading ~ kept as the home folder.

    python tools/test_ls_remote.py
"""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ls_remote  # noqa: E402


class RemotePathTest(unittest.TestCase):
    def test_home_is_kept_and_the_rest_quoted(self):
        self.assertEqual(ls_remote.remote_path("~"), '"$HOME"')
        self.assertEqual(ls_remote.remote_path("~/dev/ax_dev"), '"$HOME"/dev/ax_dev')

    def test_a_path_with_a_space_or_a_command_is_one_word(self):
        self.assertEqual(ls_remote.remote_path("/srv/a b"), "'/srv/a b'")
        self.assertEqual(ls_remote.remote_path("~/x; rm -rf /"), "\"$HOME\"/'x; rm -rf /'")


if __name__ == "__main__":
    unittest.main()
