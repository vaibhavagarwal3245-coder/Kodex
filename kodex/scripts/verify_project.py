#!/usr/bin/env python3
"""Static integrity check for ATHARVCode.xcodeproj (runs on any OS, no Xcode needed).

Catches the classes of mistakes that broke earlier revisions:
  * a build phase declared with a wrong isa (e.g. PBXBuildPhase instead of PBXResourcesBuildPhase)
  * file references whose path does not exist on disk (e.g. a wrong SQLiteService.swift path)
  * dangling object ids, sources on disk that are missing from the Sources phase, etc.

Usage:  scripts/verify_project.py [--strict]
  --strict  additionally require build-time dependencies (Python.xcframework, Toolchain/clang,
            Vendor/wamr) to be present, i.e. run it after the fetch scripts.
"""
import os
import plistlib
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PBX = os.path.join(ROOT, "ATHARVCode.xcodeproj", "project.pbxproj")
STRICT = "--strict" in sys.argv
errors, warnings = [], []


def err(msg): errors.append(msg)


# --------------------------------------------------------------------------- #
# Minimal OpenStep plist parser (the subset used by project.pbxproj)
# --------------------------------------------------------------------------- #
class Parser:
    def __init__(self, text):
        self.t, self.i = text, 0

    def ws(self):
        while self.i < len(self.t):
            if self.t[self.i].isspace():
                self.i += 1
            elif self.t.startswith("/*", self.i):
                self.i = self.t.index("*/", self.i) + 2
            elif self.t.startswith("//", self.i):
                nl = self.t.find("\n", self.i)
                self.i = len(self.t) if nl < 0 else nl + 1
            else:
                break

    def value(self):
        self.ws()
        c = self.t[self.i]
        if c == "{":
            return self.dict()
        if c == "(":
            return self.array()
        if c == '"':
            return self.quoted()
        m = re.compile(r"[A-Za-z0-9_./$\-+*]+").match(self.t, self.i)
        if not m:
            raise ValueError("unexpected %r at offset %d" % (c, self.i))
        self.i = m.end()
        return m.group(0)

    def quoted(self):
        self.i += 1
        out = []
        while self.t[self.i] != '"':
            if self.t[self.i] == "\\":
                self.i += 1
                out.append({"n": "\n", "t": "\t"}.get(self.t[self.i], self.t[self.i]))
            else:
                out.append(self.t[self.i])
            self.i += 1
        self.i += 1
        return "".join(out)

    def dict(self):
        self.i += 1
        d = {}
        while True:
            self.ws()
            if self.t[self.i] == "}":
                self.i += 1
                return d
            key = self.value()
            self.ws()
            if self.t[self.i] != "=":
                raise ValueError("expected '=' at offset %d" % self.i)
            self.i += 1
            d[key] = self.value()
            self.ws()
            if self.t[self.i] != ";":
                raise ValueError("expected ';' at offset %d" % self.i)
            self.i += 1

    def array(self):
        self.i += 1
        a = []
        while True:
            self.ws()
            if self.t[self.i] == ")":
                self.i += 1
                return a
            a.append(self.value())
            self.ws()
            if self.t[self.i] == ",":
                self.i += 1


def main():
    try:
        root = Parser(open(PBX, encoding="utf-8").read())
        root.ws()
        project = root.value()
    except Exception as exc:  # noqa: BLE001
        print("FAIL: project.pbxproj does not parse:", exc)
        return 1

    objects = project["objects"]
    ID = re.compile(r"^[0-9A-F]{24}$")
    for oid in objects:
        if not ID.match(oid):
            err("malformed object id %r" % oid)

    def get(oid, what):
        if oid not in objects:
            err("dangling reference to %s %s" % (what, oid))
            return {}
        return objects[oid]

    def isas(isa):
        return {k: v for k, v in objects.items() if v.get("isa") == isa}

    if project.get("rootObject") not in objects:
        err("rootObject missing")
    proj = get(project["rootObject"], "root")
    target = get(proj["targets"][0], "target")

    # ---- reference closure ------------------------------------------------
    for oid, o in objects.items():
        for key in ("fileRef", "productReference", "buildConfigurationList", "mainGroup", "productRefGroup"):
            if key in o:
                get(o[key], key)
        for key in ("children", "files", "buildPhases", "buildConfigurations", "targets"):
            for child in o.get(key, []) if isinstance(o.get(key), list) else []:
                get(child, key)

    # ---- build phases -----------------------------------------------------
    allowed = {"PBXSourcesBuildPhase", "PBXResourcesBuildPhase", "PBXFrameworksBuildPhase",
               "PBXShellScriptBuildPhase", "PBXCopyFilesBuildPhase", "PBXHeadersBuildPhase"}
    phases = [get(p, "phase") for p in target["buildPhases"]]
    for p in phases:
        if p.get("isa") not in allowed:
            err("invalid build phase isa %r (e.g. 'PBXBuildPhase' is not a real class)" % p.get("isa"))
    kinds = [p.get("isa") for p in phases]
    for need in ("PBXSourcesBuildPhase", "PBXResourcesBuildPhase", "PBXFrameworksBuildPhase"):
        if kinds.count(need) != 1:
            err("target needs exactly one %s (found %d)" % (need, kinds.count(need)))
    if any("PBXBuildPhase" == k for k in kinds):
        err("PBXBuildPhase must not be used")
    # script phase must run after resources and before embed
    if all(k in kinds for k in ("PBXResourcesBuildPhase", "PBXShellScriptBuildPhase", "PBXCopyFilesBuildPhase")):
        if not (kinds.index("PBXResourcesBuildPhase") < kinds.index("PBXShellScriptBuildPhase") < kinds.index("PBXCopyFilesBuildPhase")):
            err("phase order must be Resources < 'Process Python libraries' < Embed Frameworks")

    # ---- resolve file paths through the group tree ------------------------
    parent = {}
    for gid, g in isas("PBXGroup").items():
        for c in g.get("children", []):
            parent[c] = gid

    def resolve(oid):
        o = objects[oid]
        tree = o.get("sourceTree", "<group>")
        path = o.get("path", "")
        if tree == "BUILT_PRODUCTS_DIR":
            return None
        if tree == "SOURCE_ROOT":
            return os.path.join(ROOT, path)
        parts = [path] if path else []
        cur = oid
        while cur in parent:
            cur = parent[cur]
            g = objects[cur]
            if g.get("path"):
                parts.insert(0, g["path"])
        return os.path.join(ROOT, *parts)

    fetched_ok = ("Python.xcframework",)
    resolved = {}
    for oid, fr in isas("PBXFileReference").items():
        p = resolve(oid)
        if p is None:
            continue
        resolved[oid] = p
        if not os.path.exists(p):
            rel = os.path.relpath(p, ROOT)
            if rel in fetched_ok and not STRICT:
                warnings.append("%s is fetched at build time (scripts/fetch_python.sh)" % rel)
            else:
                err("file reference points to a path that does not exist: %s" % rel)
    # nested group paths must not repeat (e.g. Services/Services/...)
    for oid, p in resolved.items():
        rel = os.path.relpath(p, ROOT)
        segs = rel.split(os.sep)
        for a, b in zip(segs, segs[1:]):
            if a == b and a not in ("app",):
                err("suspicious duplicated path segment in %s" % rel)

    # ---- phase contents ---------------------------------------------------
    def phase_files(kind):
        out = []
        for p in phases:
            if p.get("isa") == kind:
                for bf in p.get("files", []):
                    fr = get(objects[bf].get("fileRef", ""), "fileRef") if bf in objects else {}
                    out.append((bf, objects[bf].get("fileRef"), fr))
        return out

    src_paths = set()
    for bf, fref, fr in phase_files("PBXSourcesBuildPhase"):
        p = resolved.get(fref)
        if not p or not p.endswith((".swift", ".c", ".m", ".mm", ".cpp")):
            err("Sources phase contains a non-source file: %s" % (p or fref))
        else:
            src_paths.add(os.path.normpath(p))
    res_names = {os.path.basename(resolved.get(fref, "")) for _, fref, _ in phase_files("PBXResourcesBuildPhase")}
    for need in ("Assets.xcassets", "app", "Toolchain"):
        if need not in res_names:
            err("Resources phase is missing %s" % need)
    for bf, fref, fr in phase_files("PBXResourcesBuildPhase"):
        if fr.get("isa") != "PBXFileReference":
            err("Resources phase entry is not a file reference")

    # every source on disk is compiled; every header belongs to the project
    disk_src, disk_hdr = set(), set()
    for base, dirs, names in os.walk(os.path.join(ROOT, "ATHARVCode")):
        dirs[:] = [d for d in dirs if d not in ("clang", "app", "Assets.xcassets")]
        for n in names:
            full = os.path.normpath(os.path.join(base, n))
            if n.endswith((".swift", ".c")):
                disk_src.add(full)
            elif n.endswith(".h"):
                disk_hdr.add(full)
    for missing in sorted(disk_src - src_paths):
        err("source file on disk is not in the Sources phase: %s" % os.path.relpath(missing, ROOT))
    for extra in sorted(src_paths - disk_src):
        err("Sources phase references a file that is not under ATHARVCode/: %s" % os.path.relpath(extra, ROOT))
    ref_paths = {os.path.normpath(p) for p in resolved.values()}
    for h in sorted(disk_hdr - ref_paths):
        err("header on disk is not referenced by the project: %s" % os.path.relpath(h, ROOT))

    # ---- settings ----------------------------------------------------------
    cfg_list = get(target["buildConfigurationList"], "configlist")
    plist = plistlib.load(open(os.path.join(ROOT, "ATHARVCode", "Info.plist"), "rb"))
    for cid in cfg_list["buildConfigurations"]:
        s = objects[cid]["buildSettings"]
        name = objects[cid]["name"]
        if s.get("MARKETING_VERSION") != plist.get("CFBundleShortVersionString"):
            err("%s: MARKETING_VERSION %r != Info.plist %r" % (name, s.get("MARKETING_VERSION"), plist.get("CFBundleShortVersionString")))
        if s.get("CURRENT_PROJECT_VERSION") != plist.get("CFBundleVersion"):
            err("%s: CURRENT_PROJECT_VERSION mismatch with Info.plist" % name)
        if s.get("ENABLE_USER_SCRIPT_SANDBOXING") != "NO":
            err("%s: ENABLE_USER_SCRIPT_SANDBOXING must be NO for the Python script phase" % name)
        if "@executable_path/Frameworks" not in s.get("LD_RUNPATH_SEARCH_PATHS", ""):
            err("%s: LD_RUNPATH_SEARCH_PATHS must include @executable_path/Frameworks (embedded Python.framework)" % name)
        bridging = s.get("SWIFT_OBJC_BRIDGING_HEADER", "")
        if not os.path.isfile(os.path.join(ROOT, bridging)):
            err("%s: bridging header not found: %s" % (name, bridging))
        if "-lvmlib" not in s.get("OTHER_LDFLAGS", ""):
            err("%s: OTHER_LDFLAGS must link -lvmlib" % name)
    # With GENERATE_INFOPLIST_FILE = NO Xcode does not add these keys; the built app would have no bundle id.
    required = {"CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)", "CFBundleExecutable": "$(EXECUTABLE_NAME)",
                "CFBundleName": "$(PRODUCT_NAME)", "CFBundlePackageType": None, "CFBundleInfoDictionaryVersion": None,
                "CFBundleShortVersionString": None, "CFBundleVersion": None, "CFBundleDisplayName": None}
    for k, expected in required.items():
        if k not in plist:
            err("Info.plist missing %s (required because GENERATE_INFOPLIST_FILE = NO)" % k)
        elif expected and plist[k] != expected:
            err("Info.plist %s should be %s, found %r" % (k, expected, plist[k]))

    # script phase target file
    for p in phases:
        if p.get("isa") == "PBXShellScriptBuildPhase":
            m = re.search(r'\$PROJECT_DIR/([^"\s]+)', p.get("shellScript", ""))
            if not m or not os.path.isfile(os.path.join(ROOT, m.group(1))):
                err("script phase references a missing script: %s" % (m.group(1) if m else p.get("shellScript")))

    # ---- build-time dependencies -------------------------------------------
    deps = {
        "Python.xcframework/build": "scripts/fetch_python.sh",
        "ATHARVCode/Toolchain/clang/gen/bundle.js": "scripts/fetch_clang_toolchain.sh",
        "Vendor/wamr/include/wasm_export.h": "scripts/build_wamr.sh",
        "Vendor/wamr/iphoneos/libvmlib.a": "scripts/build_wamr.sh",
        "Vendor/wamr/iphonesimulator/libvmlib.a": "scripts/build_wamr.sh",
    }
    for rel, producer in deps.items():
        if os.path.exists(os.path.join(ROOT, rel)):
            continue
        if STRICT:
            err("missing build dependency %s (created by %s)" % (rel, producer))
        else:
            warnings.append("build dependency %s not present yet (created by %s)" % (rel, producer))

    for w in warnings:
        print("note:", w)
    if errors:
        for e in errors:
            print("ERROR:", e)
        print("FAIL: %d error(s)" % len(errors))
        return 1
    print("OK: project.pbxproj parsed (%d objects); references, phases, sources and settings are consistent%s."
          % (len(objects), " [strict]" if STRICT else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
