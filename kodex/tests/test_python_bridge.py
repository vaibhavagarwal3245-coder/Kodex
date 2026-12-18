"""Linux regression tests for the Python runner + C bridge (real CPython, no mocks).

Run:  python3 tests/test_python_bridge.py   (needs gcc and python3-dev)
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP_DIR = os.path.join(ROOT, "ATHARVCode", "Resources", "app")
HARNESS = os.path.join(tempfile.gettempdir(), "atharv_bridge_harness")


def build_harness():
    cfg = lambda *a: subprocess.check_output(["python3-config", *a], text=True).split()
    cmd = ["gcc", "-Wall", "-Wextra", "-Wno-unused-parameter", "-o", HARNESS,
           os.path.join(ROOT, "tests", "bridge_harness.c"),
           os.path.join(ROOT, "ATHARVCode", "Runtime", "PythonBridge.c"),
           *cfg("--includes"), *cfg("--ldflags", "--embed"), "-lpthread"]
    subprocess.check_call(cmd)


class Bridge(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        build_harness()

    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.site = os.path.join(self.dir, "site")

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def run_script(self, source, stdin="", extra=(), timeout=30):
        path = os.path.join(self.dir, "main.py")
        with open(path, "w") as f:
            f.write(textwrap.dedent(source))
        p = subprocess.run([HARNESS, path, self.dir, APP_DIR, self.site, "--stdin", stdin, *extra],
                           capture_output=True, text=True, timeout=timeout)
        return p.stdout, p.stderr

    def test_stdout_and_stderr_are_separate(self):
        out, err = self.run_script("import sys\nprint('a')\nprint('b', file=sys.stderr)\n")
        self.assertIn("a\n", out); self.assertIn("EXIT=0", out)
        self.assertEqual(err, "b\n")

    def test_input_with_prompt(self):
        out, _ = self.run_script("n=input('Name? ')\nprint('Hi,', n)\nprint(int(input())*2)\n", stdin="Ada\n21\n")
        self.assertIn("Name? Hi, Ada", out); self.assertIn("42", out)

    def test_input_eof_raises_eoferror(self):
        out, err = self.run_script("input()\n")
        self.assertIn("EOFError", err); self.assertIn("EXIT=1", out)

    def test_sys_stdin_iteration_and_read(self):
        out, _ = self.run_script("import sys\nfor l in sys.stdin: print(l.strip().upper())\n", stdin="x\ny\n")
        self.assertIn("X\nY\n", out)

    def test_unicode_roundtrip(self):
        out, _ = self.run_script("print(input()[::-1])\n", stdin="héllo ✓\n")
        self.assertIn("✓ olléh", out)

    def test_syntax_error_reported(self):
        out, err = self.run_script("print('x'\n")
        self.assertIn("SyntaxError", err); self.assertIn("EXIT=1", out)
        self.assertIn("main.py", err)

    def test_traceback_hides_runner_frames_and_shows_source(self):
        out, err = self.run_script("def f():\n    return 1/0\nf()\n")
        self.assertIn("Traceback", err); self.assertIn("ZeroDivisionError", err)
        self.assertNotIn("atharv_runner", err)
        self.assertIn("return 1/0", err)

    def test_exit_codes(self):
        self.assertIn("EXIT=3", self.run_script("import sys\nsys.exit(3)\n")[0])
        self.assertIn("EXIT=0", self.run_script("import sys\nsys.exit()\n")[0])
        out, err = self.run_script("import sys\nsys.exit('bad')\n")
        self.assertIn("EXIT=1", out); self.assertIn("bad", err)

    def test_os_exit_cannot_kill_host(self):
        out, _ = self.run_script("import os\nos._exit(5)\n")
        self.assertIn("EXIT=5", out)

    def test_stdlib_imports(self):
        mods = "json math re datetime collections itertools random decimal fractions hashlib sqlite3 statistics csv zipfile base64 uuid pathlib dataclasses enum heapq bisect textwrap".split()
        out, err = self.run_script("import " + ",".join(mods) + "\nprint('stdlib-ok')\n")
        self.assertIn("stdlib-ok", out, err)

    def test_file_io_in_project_dir(self):
        out, _ = self.run_script("open('note.txt','w').write('persist')\nprint(open('note.txt').read())\n")
        self.assertIn("persist", out)
        self.assertTrue(os.path.exists(os.path.join(self.dir, "note.txt")))

    def test_local_module_import_and_reload_on_second_run(self):
        with open(os.path.join(self.dir, "helper.py"), "w") as f:
            f.write("VALUE = 1\n")
        path = os.path.join(self.dir, "main.py")
        with open(path, "w") as f:
            f.write("import helper\nprint('value', helper.VALUE)\n")
        # first run in a separate process; then verify module cache is dropped within one process
        main2 = os.path.join(self.dir, "main2.py")
        with open(main2, "w") as f:
            f.write("import helper\nprint('value', helper.VALUE)\nopen('helper.py','w').write('VALUE = 2\\n')\n")
        p = subprocess.run([HARNESS, main2, self.dir, APP_DIR, self.site, "--twice"], capture_output=True, text=True)
        self.assertIn("value 1", p.stdout); self.assertIn("value 2", p.stdout)

    def test_missing_module_gives_hint(self):
        _, err = self.run_script("import not_a_real_module_xyz\n")
        self.assertIn("ModuleNotFoundError", err); self.assertIn("pure-Python", err)

    def test_interrupt_stops_busy_loop(self):
        out, err = self.run_script("while True:\n    pass\n", extra=("--interrupt-ms", "400"), timeout=20)
        self.assertIn("EXIT=130", out); self.assertIn("KeyboardInterrupt", err)

    def test_interrupt_stops_blocked_input(self):
        out, err = self.run_script("input('wait> ')\n", extra=("--keep-stdin-open", "--interrupt-ms", "400"), timeout=20)
        self.assertRegex(out, r"EXIT=(130|1)")

    def test_state_isolated_between_runs(self):
        path = os.path.join(self.dir, "a.py")
        with open(path, "w") as f:
            f.write("try:\n    x\nexcept NameError:\n    print('clean')\nx = 1\n")
        p = subprocess.run([HARNESS, path, self.dir, APP_DIR, self.site, "--twice"], capture_output=True, text=True)
        self.assertEqual(p.stdout.count("clean"), 2)

    # ---- packages -------------------------------------------------------
    def make_wheel(self, name="demo_pkg", version="1.0", extra=None, purelib=True, tag="py3-none-any"):
        path = os.path.join(self.dir, "%s-%s-%s.whl" % (name, version, tag))
        di = "%s-%s.dist-info" % (name, version)
        with zipfile.ZipFile(path, "w") as z:
            z.writestr(name + "/__init__.py", "def hello():\n    return 'from wheel'\n")
            z.writestr(di + "/METADATA", "Metadata-Version: 2.1\nName: %s\nVersion: %s\nRequires-Dist: six\nRequires-Dist: x; extra == 'dev'\n\n" % (name, version))
            z.writestr(di + "/WHEEL", "Wheel-Version: 1.0\nRoot-Is-Purelib: %s\nTag: %s\n" % (str(purelib).lower(), tag))
            z.writestr(di + "/RECORD", "%s/__init__.py,,\n%s/METADATA,,\n%s/WHEEL,,\n%s/RECORD,,\n" % (name, di, di, di))
            for n, c in (extra or {}).items():
                z.writestr(n, c)
        return path

    def call(self, fn, arg=""):
        p = subprocess.run([HARNESS, "x", self.dir, APP_DIR, self.site, "--call", fn, "--arg", arg], capture_output=True, text=True)
        line = [l for l in p.stdout.splitlines() if l.startswith("CALL")][0]
        return json.loads(line.split("out=", 1)[1])

    def test_wheel_install_import_list_remove(self):
        whl = self.make_wheel()
        r = self.call("install_wheel", json.dumps({"path": whl}))
        self.assertTrue(r["ok"], r); self.assertIn("six", r["requires"]); self.assertNotIn("x", r["requires"])
        out, err = self.run_script("import demo_pkg\nprint(demo_pkg.hello())\n")
        self.assertIn("from wheel", out, err)
        lst = self.call("list_packages")
        self.assertEqual([p["name"] for p in lst["packages"]], ["demo_pkg"])
        rm = self.call("remove_package", json.dumps({"name": "demo-pkg"}))
        self.assertTrue(rm["ok"], rm)
        self.assertEqual(self.call("list_packages")["packages"], [])
        self.assertFalse(os.path.exists(os.path.join(self.site, "demo_pkg")))

    def test_native_wheel_rejected(self):
        whl = self.make_wheel(extra={"demo_pkg/_speedups.cpython-313-darwin.so": "x"})
        r = self.call("install_wheel", json.dumps({"path": whl}))
        self.assertFalse(r["ok"]); self.assertIn("native code", r["message"])

    def test_platform_wheel_rejected(self):
        whl = self.make_wheel(tag="cp313-cp313-macosx_11_0_arm64", purelib=False)
        r = self.call("install_wheel", json.dumps({"path": whl}))
        self.assertFalse(r["ok"])

    def test_path_traversal_rejected(self):
        whl = self.make_wheel(extra={"../evil.py": "x"})
        r = self.call("install_wheel", json.dumps({"path": whl}))
        self.assertFalse(r["ok"]); self.assertIn("Unsafe", r["message"])

    def test_not_a_wheel(self):
        p = os.path.join(self.dir, "junk.whl")
        open(p, "w").write("nope")
        self.assertFalse(self.call("install_wheel", json.dumps({"path": p}))["ok"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
