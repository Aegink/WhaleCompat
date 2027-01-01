#!/usr/bin/env python3
"""Generate a real, openable WhaleCompat.xcodeproj using only Python stdlib.

The project intentionally uses one iOS application target.  The external
patch-helper/install-helper/ldid/WhaleSim binaries are built by Scripts/build.sh
and copied into the app bundle; they must NOT be Compile Sources because each
has its own main().

Run:
    python3 Scripts/generate_xcodeproj.py
    python3 Scripts/generate_xcodeproj.py --check
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Sequence, Tuple

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "Scripts"))
from entitlements_utils import validate_app_entitlements  # noqa: E402

PROJECT_NAME = "WhaleCompat"
BUNDLE_ID = "dev.whalecompat.app"
MARKETING_VERSION = "1.0.0"
CURRENT_PROJECT_VERSION = "1"
DEPLOYMENT_TARGET = "17.0"

SOURCE_EXTS = {".swift", ".m", ".mm", ".c", ".cc", ".cpp", ".cxx"}
HEADER_EXTS = {".h", ".hpp", ".hh", ".hxx"}
RESOURCE_EXTS = {
    ".xcassets", ".json", ".plist", ".strings", ".xcstrings", ".xib", ".storyboard",
    ".png", ".jpg", ".jpeg", ".gif", ".pdf", ".svg", ".ttf", ".otf", ".car",
    ".framework", ".bundle", ".plugin",
}
EXCLUDE_PARTS = {
    "third_party", "third-party", "tests", "test", "cli", "tools", "examples",
    "example", "benchmarks", "node_modules", "__pycache__",
}
TEST_NAME_RE = re.compile(r"(^|[-_./])(test|tests)[-_]?", re.IGNORECASE)
CLI_NAME_RE = re.compile(r"cli", re.IGNORECASE)


def deterministic_id(kind: str, rel: str) -> str:
    digest = hashlib.sha1(f"{kind}:{rel}".encode("utf-8")).hexdigest()
    return digest[:24].upper()


def is_excluded_source(rel: Path, ext: str) -> bool:
    parts = {p.lower() for p in rel.parts}
    if parts & EXCLUDE_PARTS:
        return True
    name = rel.name.lower()
    if name in {"main.cpp", "main.c", "main.cc", "main.cxx", "main.m", "main.mm"}:
        return True
    if ext in {".cpp", ".cc", ".cxx", ".c", ".mm", ".m"} and CLI_NAME_RE.search(name):
        return True
    if TEST_NAME_RE.search(name) or name.endswith(("_test.cpp", "_test.c", "_test.mm", "_test.m")):
        return True
    return False


def file_type(path: Path) -> str:
    suffix = path.suffix.lower()
    if suffix == ".swift":
        return "sourcecode.swift"
    if suffix == ".m":
        return "sourcecode.c.objc"
    if suffix == ".mm":
        return "sourcecode.cpp.objcpp"
    if suffix == ".c":
        return "sourcecode.c.c"
    if suffix in {".cpp", ".cc", ".cxx"}:
        return "sourcecode.cpp.cpp"
    if suffix in HEADER_EXTS:
        return "sourcecode.c.h"
    if suffix == ".xcassets":
        return "folder.assetcatalog"
    if suffix == ".plist":
        return "text.plist.xml"
    if suffix == ".json":
        return "text.json"
    if suffix in {".png", ".jpg", ".jpeg", ".gif", ".pdf", ".svg"}:
        return "image"
    if suffix in {".xib", ".storyboard"}:
        return "file.xib"
    if suffix in {".ttf", ".otf"}:
        return "file"
    return "text"


@dataclass
class CollectedFile:
    path: Path
    rel: str
    role: str  # source, header, resource, config
    file_id: str
    build_id: Optional[str] = None


class ProjectWriter:
    def __init__(self, root: Path):
        self.root = root
        self.objects: Dict[str, Dict[str, Any]] = {}
        self.groups: Dict[str, str] = {}
        self.files: List[CollectedFile] = []
        self.source_build_ids: List[str] = []
        self.resource_build_ids: List[str] = []
        self.group_children: Dict[str, List[str]] = {}

        self.id_root_group = deterministic_id("group", "")
        self.id_products_group = deterministic_id("group", "Products")
        self.id_product = deterministic_id("file", "WhaleCompat.app")
        self.id_project = deterministic_id("project", "WhaleCompat")
        self.id_target = deterministic_id("target", "WhaleCompat")
        self.id_sources_phase = deterministic_id("phase", "sources")
        self.id_frameworks_phase = deterministic_id("phase", "frameworks")
        self.id_resources_phase = deterministic_id("phase", "resources")
        self.id_project_config_list = deterministic_id("configlist", "project")
        self.id_target_config_list = deterministic_id("configlist", "target")
        self.id_debug_project = deterministic_id("config", "project-debug")
        self.id_release_project = deterministic_id("config", "project-release")
        self.id_debug_target = deterministic_id("config", "target-debug")
        self.id_release_target = deterministic_id("config", "target-release")

    def add_object(self, object_id: str, obj: Dict[str, Any]) -> None:
        obj["isa"] = obj.get("isa") or "PBXObject"
        self.objects[object_id] = obj

    def ensure_group(self, rel_dir: str) -> str:
        if rel_dir in self.groups:
            return self.groups[rel_dir]
        if not rel_dir:
            gid = self.id_root_group
            self.groups[""] = gid
            self.group_children[gid] = []
            self.add_object(gid, {
                "isa": "PBXGroup",
                "children": [],
                "path": "",
                "sourceTree": "<group>",
            })
            return gid

        parts = Path(rel_dir).parts
        parent_rel = "/".join(parts[:-1])
        parent_id = self.ensure_group(parent_rel)
        gid = deterministic_id("group", rel_dir)
        self.groups[rel_dir] = gid
        self.group_children[gid] = []
        self.add_object(gid, {
            "isa": "PBXGroup",
            "children": [],
            "path": parts[-1],
            "sourceTree": "<group>",
        })
        if gid not in self.group_children[parent_id]:
            self.group_children[parent_id].append(gid)
        return gid

    def add_file(self, path: Path, role: str) -> CollectedFile:
        rel = path.relative_to(self.root).as_posix()
        fid = deterministic_id("file", rel)
        gid = self.ensure_group(str(Path(rel).parent))
        # The file reference is owned by its parent group.
        if fid not in self.group_children[gid]:
            self.group_children[gid].append(fid)

        is_dir = path.is_dir()
        ftype = file_type(path)
        self.add_object(fid, {
            "isa": "PBXFileReference",
            "lastKnownFileType": ftype,
            "name": path.name,
            "path": path.name if not is_dir else path.name,
            "sourceTree": "<group>",
        })

        build_id = None
        if role in {"source", "resource"}:
            build_id = deterministic_id("buildfile", rel)
            build_obj: Dict[str, Any] = {
                "isa": "PBXBuildFile",
                "fileRef": fid,
            }
            if role == "resource" and path.suffix.lower() == ".xcassets":
                build_obj["settings"] = {"ATTRIBUTES": ["RemoveHeadersOnCopy"]}
            self.add_object(build_id, build_obj)
            if role == "source":
                self.source_build_ids.append(build_id)
            else:
                self.resource_build_ids.append(build_id)

        item = CollectedFile(path=path, rel=rel, role=role, file_id=fid, build_id=build_id)
        self.files.append(item)
        return item

    def collect(self) -> None:
        # Stable module groups even when a parallel developer has not created
        # files yet.
        for known in [
            "Sources", "Sources/App", "Sources/App/Services", "Sources/Engine",
            "Sources/RootBridge", "Sources/CoreBridge", "Sources/CoreKit",
        ]:
            self.ensure_group(known)

        self.collect_app()
        self.collect_extension("Sources/Engine", {"swift"})
        self.collect_rootbridge()
        self.collect_corebridge()
        self.collect_corekit()
        self.collect_configs()

    def collect_app(self) -> None:
        app = self.root / "Sources/App"
        if not app.exists():
            return
        for path in sorted(app.rglob("*")):
            if path.is_dir():
                continue
            rel = path.relative_to(self.root)
            parts = {p.lower() for p in rel.parts}
            if "tools" in parts:
                continue
            if any(part.endswith(".xcassets") for part in rel.parts):
                # The whole asset catalog is added as one folder reference.
                continue
            suffix = path.suffix.lower()
            if suffix in SOURCE_EXTS:
                self.add_file(path, "source")
            elif suffix in HEADER_EXTS:
                self.add_file(path, "header")
            elif suffix == ".xcassets":
                # rglob returns files inside asset catalog; the directory is
                # added separately below.
                continue
            elif suffix in {".plist", ".entitlements"} or path.name in {
                "WhaleCompat-Bridging-Header.h", "module.modulemap"
            }:
                self.add_file(path, "config")
            elif suffix in RESOURCE_EXTS or path.name in {"plugin.json"}:
                self.add_file(path, "resource")

        for asset in sorted(app.rglob("*.xcassets")):
            if asset.is_dir():
                self.add_file(asset, "resource")

    def collect_extension(self, directory: str, exts: set[str]) -> None:
        base = self.root / directory
        if not base.exists():
            return
        for path in sorted(base.rglob("*")):
            if not path.is_file():
                continue
            suffix = path.suffix.lower()
            if suffix in {f".{e}" for e in exts} or suffix in SOURCE_EXTS:
                if is_excluded_source(path.relative_to(self.root), suffix):
                    continue
                self.add_file(path, "source")
            elif suffix in HEADER_EXTS:
                self.add_file(path, "header")
            elif suffix in {".plist", ".entitlements", ".modulemap"}:
                self.add_file(path, "config")

    def collect_rootbridge(self) -> None:
        base = self.root / "Sources/RootBridge"
        if not base.exists():
            return
        for path in sorted(base.rglob("*")):
            if not path.is_file():
                continue
            suffix = path.suffix.lower()
            if suffix in {".swift", ".m", ".mm", ".c", ".cpp"}:
                if is_excluded_source(path.relative_to(self.root), suffix):
                    continue
                self.add_file(path, "source")
            elif suffix in HEADER_EXTS or suffix == ".modulemap":
                self.add_file(path, "header" if suffix in HEADER_EXTS else "config")

    def collect_corebridge(self) -> None:
        base = self.root / "Sources/CoreBridge"
        if not base.exists():
            return
        for path in sorted(base.rglob("*")):
            if not path.is_file():
                continue
            suffix = path.suffix.lower()
            if suffix in {".mm", ".m", ".cpp", ".c", ".cc"}:
                self.add_file(path, "source")
            elif suffix in HEADER_EXTS or suffix == ".modulemap":
                self.add_file(path, "header" if suffix in HEADER_EXTS else "config")

    def collect_corekit(self) -> None:
        base = self.root / "Sources/CoreKit"
        if not base.exists():
            return
        for path in sorted(base.rglob("*")):
            if not path.is_file():
                continue
            suffix = path.suffix.lower()
            if suffix in SOURCE_EXTS and is_excluded_source(path.relative_to(self.root), suffix):
                continue
            if suffix in SOURCE_EXTS:
                self.add_file(path, "source")
            elif suffix in HEADER_EXTS:
                # Third-party headers are search paths but are not added to
                # the Xcode navigator to avoid a giant generated project.
                if "third_party" in {p.lower() for p in path.relative_to(self.root).parts}:
                    continue
                self.add_file(path, "header")

    def collect_configs(self) -> None:
        # These are referenced even when the App module has not yet added
        # them. The fallback files are maintained by the build owner.
        for rel in [
            "Sources/App/Info.plist",
            "Sources/App/WhaleCompat.entitlements",
            "Sources/App/Resources/WhaleCompat.entitlements",
            "Scripts/WhaleCompat-Info.plist",
            "Scripts/whalecompat.app.entitlements.plist",
        ]:
            path = self.root / rel
            if path.exists():
                self.add_file(path, "config")

    def choose_info_plist(self) -> str:
        candidates = [
            self.root / "Sources/App/Info.plist",
            self.root / "Scripts/WhaleCompat-Info.plist",
        ]
        for p in candidates:
            if p.exists():
                return f"$(SRCROOT)/{p.relative_to(self.root).as_posix()}"
        return "$(SRCROOT)/Sources/App/Info.plist"

    def choose_entitlements(self) -> str:
        app_dir = self.root / "Sources/App"
        canonical_source = app_dir / "WhaleCompat.entitlements"
        if canonical_source.exists():
            # Fail generation rather than silently selecting a fallback that
            # differs from the App owner's checked-in entitlement contract.
            validate_app_entitlements(canonical_source)

        candidates: List[Path] = []
        if app_dir.exists():
            candidates.extend(app_dir.rglob("*.entitlements"))
        candidates.append(self.root / "Scripts/whalecompat.app.entitlements.plist")
        existing = [p for p in candidates if p.exists()]
        # Prefer persona-mgmt shell entitlement.
        for p in existing:
            try:
                import plistlib
                data = plistlib.loads(p.read_bytes())
                if data.get("com.apple.private.persona-mgmt") is True:
                    return f"$(SRCROOT)/{p.relative_to(self.root).as_posix()}"
            except Exception:
                pass
        if existing:
            return f"$(SRCROOT)/{existing[0].relative_to(self.root).as_posix()}"
        return "$(SRCROOT)/Sources/App/WhaleCompat.entitlements"

    def build_objects(self) -> None:
        # Product group and product reference.
        self.ensure_group("Products")
        self.add_object(self.id_product, {
            "isa": "PBXFileReference",
            "explicitFileType": "wrapper.application",
            "includeInIndex": 0,
            "path": f"{PROJECT_NAME}.app",
            "sourceTree": "BUILT_PRODUCTS_DIR",
        })
        self.group_children[self.id_products_group] = [self.id_product]

        # Build phases.
        self.add_object(self.id_sources_phase, {
            "isa": "PBXSourcesBuildPhase",
            "buildActionMask": 2147483647,
            "files": self.source_build_ids,
            "runOnlyForDeploymentPostprocessing": 0,
        })
        self.add_object(self.id_frameworks_phase, {
            "isa": "PBXFrameworksBuildPhase",
            "buildActionMask": 2147483647,
            "files": [],
            "runOnlyForDeploymentPostprocessing": 0,
        })
        self.add_object(self.id_resources_phase, {
            "isa": "PBXResourcesBuildPhase",
            "buildActionMask": 2147483647,
            "files": self.resource_build_ids,
            "runOnlyForDeploymentPostprocessing": 0,
        })

        info_plist = self.choose_info_plist()
        entitlements = self.choose_entitlements()
        header_paths = [
            "$(inherited)",
            "$(SRCROOT)/Sources/App",
            "$(SRCROOT)/Sources/App/Services",
            "$(SRCROOT)/Sources/CoreBridge",
            "$(SRCROOT)/Sources/RootBridge",
            "$(SRCROOT)/Sources/CoreKit",
            "$(SRCROOT)/Sources/CoreKit/**",
            "$(SRCROOT)/Sources/CoreKit/third_party",
            "$(SRCROOT)/Sources/CoreKit/third_party/**",
        ]
        definitions = [
            "$(inherited)",
            "WHALE_IOS_BUILD=1",
            'WHALE_COMPAT_VERSION="$(MARKETING_VERSION)"',
            'WHALE_COMPAT_BUILD="$(CURRENT_PROJECT_VERSION)"',
        ]
        common_target = {
            "ALWAYS_SEARCH_USER_PATHS": "NO",
            "CLANG_ANALYZER_NONNULL": "YES",
            "CLANG_ENABLE_MODULES": "YES",
            "CLANG_ENABLE_OBJC_ARC": "YES",
            "CLANG_CXX_LANGUAGE_STANDARD": "c++17",
            "CLANG_CXX_LIBRARY": "libc++",
            "CODE_SIGN_STYLE": "Manual",
            "CODE_SIGN_IDENTITY": "-",
            "CODE_SIGNING_ALLOWED": "YES",
            "CODE_SIGNING_REQUIRED": "NO",
            "DEVELOPMENT_TEAM": "",
            "PROVISIONING_PROFILE_SPECIFIER": "",
            "CURRENT_PROJECT_VERSION": CURRENT_PROJECT_VERSION,
            "MARKETING_VERSION": MARKETING_VERSION,
            "GENERATE_INFOPLIST_FILE": "NO",
            "INFOPLIST_FILE": info_plist,
            "CODE_SIGN_ENTITLEMENTS": entitlements,
            "SWIFT_OBJC_BRIDGING_HEADER": "$(SRCROOT)/Sources/App/WhaleCompat-Bridging-Header.h",
            "SWIFT_VERSION": "5.0",
            "IPHONEOS_DEPLOYMENT_TARGET": DEPLOYMENT_TARGET,
            "TARGETED_DEVICE_FAMILY": "\"1,2\"",
            "SDKROOT": "iphoneos",
            "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator",
            "HEADER_SEARCH_PATHS": header_paths,
            "GCC_PREPROCESSOR_DEFINITIONS": definitions,
            "OTHER_LDFLAGS": ["$(inherited)", "-ObjC", "-lz", "-llzma", "-lsqlite3", "-lc++"],
            "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks"],
            "ENABLE_USER_SCRIPT_SANDBOXING": "NO",
            "ENABLE_PREVIEWS": "YES",
            "SWIFT_EMIT_LOC_STRINGS": "YES",
            "PRODUCT_BUNDLE_IDENTIFIER": BUNDLE_ID,
            "PRODUCT_NAME": "$(TARGET_NAME)",
        }

        self.add_object(self.id_debug_target, {
            "isa": "XCBuildConfiguration",
            "buildSettings": {
                **common_target,
                "DEBUG_INFORMATION_FORMAT": "dwarf",
                "ENABLE_TESTABILITY": "YES",
                "ONLY_ACTIVE_ARCH": "YES",
                "SWIFT_OPTIMIZATION_LEVEL": "-Onone",
            },
            "name": "Debug",
        })
        self.add_object(self.id_release_target, {
            "isa": "XCBuildConfiguration",
            "buildSettings": {
                **common_target,
                "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
                "ENABLE_NS_ASSERTIONS": "NO",
                "SWIFT_COMPILATION_MODE": "wholemodule",
                "SWIFT_OPTIMIZATION_LEVEL": "-O",
            },
            "name": "Release",
        })
        self.add_object(self.id_debug_project, {
            "isa": "XCBuildConfiguration",
            "buildSettings": {
                "ALWAYS_SEARCH_USER_PATHS": "NO",
                "CLANG_ANALYZER_NONNULL": "YES",
                "CLANG_ENABLE_MODULES": "YES",
                "CLANG_ENABLE_OBJC_ARC": "YES",
                "COPY_PHASE_STRIP": "NO",
                "DEBUG_INFORMATION_FORMAT": "dwarf",
                "ENABLE_STRICT_OBJC_MSGSEND": "YES",
                "GCC_C_LANGUAGE_STANDARD": "gnu17",
                "GCC_NO_COMMON_BLOCKS": "YES",
                "IPHONEOS_DEPLOYMENT_TARGET": DEPLOYMENT_TARGET,
                "SDKROOT": "iphoneos",
                "SWIFT_VERSION": "5.0",
            },
            "name": "Debug",
        })
        self.add_object(self.id_release_project, {
            "isa": "XCBuildConfiguration",
            "buildSettings": {
                "ALWAYS_SEARCH_USER_PATHS": "NO",
                "CLANG_ANALYZER_NONNULL": "YES",
                "CLANG_ENABLE_MODULES": "YES",
                "CLANG_ENABLE_OBJC_ARC": "YES",
                "COPY_PHASE_STRIP": "YES",
                "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
                "ENABLE_NS_ASSERTIONS": "NO",
                "ENABLE_STRICT_OBJC_MSGSEND": "YES",
                "GCC_C_LANGUAGE_STANDARD": "gnu17",
                "GCC_NO_COMMON_BLOCKS": "YES",
                "IPHONEOS_DEPLOYMENT_TARGET": DEPLOYMENT_TARGET,
                "SDKROOT": "iphoneos",
                "SWIFT_VERSION": "5.0",
            },
            "name": "Release",
        })

        self.add_object(self.id_target_config_list, {
            "isa": "XCConfigurationList",
            "buildConfigurations": [self.id_debug_target, self.id_release_target],
            "defaultConfigurationIsVisible": 0,
            "defaultConfigurationName": "Release",
        })
        self.add_object(self.id_project_config_list, {
            "isa": "XCConfigurationList",
            "buildConfigurations": [self.id_debug_project, self.id_release_project],
            "defaultConfigurationIsVisible": 0,
            "defaultConfigurationName": "Release",
        })

        self.add_object(self.id_target, {
            "isa": "PBXNativeTarget",
            "buildConfigurationList": self.id_target_config_list,
            "buildPhases": [self.id_sources_phase, self.id_frameworks_phase, self.id_resources_phase],
            "buildRules": [],
            "dependencies": [],
            "name": PROJECT_NAME,
            "productName": PROJECT_NAME,
            "productReference": self.id_product,
            "productType": "com.apple.product-type.application",
        })

        # Fill group children after every file/group was collected.
        for gid, children in self.group_children.items():
            if gid in self.objects and self.objects[gid].get("isa") == "PBXGroup":
                self.objects[gid]["children"] = children

        self.add_object(self.id_project, {
            "isa": "PBXProject",
            "attributes": {
                "BuildIndependentTargetsInParallel": "YES",
                "LastSwiftUpdateCheck": "1500",
                "LastUpgradeCheck": "1500",
                "TargetAttributes": {
                    self.id_target: {
                        "CreatedOnToolsVersion": "15.0",
                        "ProvisioningStyle": "Manual",
                    }
                },
            },
            "buildConfigurationList": self.id_project_config_list,
            "compatibilityVersion": "Xcode 14.0",
            "developmentRegion": "en",
            "hasScannedForEncodings": 0,
            "knownRegions": ["en", "Base", "zh-Hans"],
            "mainGroup": self.id_root_group,
            "productRefGroup": self.id_products_group,
            "projectDirPath": "",
            "projectRoot": "",
            "targets": [self.id_target],
        })

    def serialize(self) -> str:
        def quote(value: str) -> str:
            if value == "":
                return '""'
            if re.fullmatch(r"[A-Za-z0-9_./$-]+", value):
                return value
            escaped = value.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")
            return f'"{escaped}"'

        def render(value: Any, level: int = 0) -> str:
            indent = "  " * level
            child_indent = "  " * (level + 1)
            if isinstance(value, dict):
                if not value:
                    return "{}"
                lines = ["{"]
                for key, item in value.items():
                    lines.append(f"{child_indent}{quote(str(key))} = {render(item, level + 1)};")
                lines.append(indent + "}")
                return "\n".join(lines)
            if isinstance(value, list):
                if not value:
                    return "()"
                lines = ["("]
                for item in value:
                    lines.append(f"{child_indent}{render(item, level + 1)},")
                lines.append(f"{indent})")
                return "\n".join(lines)
            if isinstance(value, bool):
                return "YES" if value else "NO"
            if isinstance(value, (int, float)):
                return str(value)
            return quote(str(value))

        objects_lines = ["objects = {"]
        for oid in sorted(self.objects):
            objects_lines.append(f"\t\t{oid} = {render(self.objects[oid], 2)};")
        objects_lines.append("\t};")
        root = (
            "// !$*UTF8*$!\n"
            "{\n"
            "\tarchiveVersion = 1;\n"
            "\tclasses = {\n\t};\n"
            "\tobjectVersion = 56;\n"
            "\t" + "\n\t".join(objects_lines) + "\n"
            f"\trootObject = {self.id_project};\n"
            "}\n"
        )
        return root

    def write_scheme(self, project_dir: Path) -> None:
        scheme_dir = project_dir / "xcshareddata" / "xcschemes"
        scheme_dir.mkdir(parents=True, exist_ok=True)
        scheme = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1500"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{self.id_target}"
               BuildableName = "WhaleCompat.app"
               BlueprintName = "WhaleCompat"
               ReferencedContainer = "container:WhaleCompat.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
      </Testables>
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{self.id_target}"
            BuildableName = "WhaleCompat.app"
            BlueprintName = "WhaleCompat"
            ReferencedContainer = "container:WhaleCompat.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{self.id_target}"
            BuildableName = "WhaleCompat.app"
            BlueprintName = "WhaleCompat"
            ReferencedContainer = "container:WhaleCompat.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
'''
        (scheme_dir / "WhaleCompat.xcscheme").write_text(scheme, encoding="utf-8")

    def write(self, output: Path) -> None:
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(self.serialize(), encoding="utf-8")
        self.write_scheme(output.parent)


def parse_openstep(text: str) -> Dict[str, Any]:
    """Minimal OpenStep plist parser sufficient for generated pbxproj."""
    i = 0
    n = len(text)

    def skip_ws_comments() -> None:
        nonlocal i
        while i < n:
            if text[i].isspace():
                i += 1
            elif text.startswith("//", i):
                j = text.find("\n", i)
                i = n if j < 0 else j + 1
            elif text.startswith("/*", i):
                j = text.find("*/", i + 2)
                i = n if j < 0 else j + 2
            else:
                break

    def parse_string() -> str:
        nonlocal i
        if text[i] != '"':
            start = i
            while i < n and text[i] not in "=;{},()\"":
                i += 1
            return text[start:i].strip()
        i += 1
        chars = []
        while i < n:
            c = text[i]
            if c == "\\":
                if i + 1 < n:
                    nxt = text[i + 1]
                    mapping = {"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\"}
                    chars.append(mapping.get(nxt, nxt))
                    i += 2
                    continue
            if c == '"':
                i += 1
                return "".join(chars)
            chars.append(c)
            i += 1
        raise ValueError("unterminated string")

    def parse_value() -> Any:
        nonlocal i
        skip_ws_comments()
        if text[i] == "{":
            i += 1
            result: Dict[str, Any] = {}
            while True:
                skip_ws_comments()
                if i >= n or text[i] == "}":
                    i += 1
                    return result
                key = parse_string()
                skip_ws_comments()
                if text[i] == "=":
                    i += 1
                value = parse_value()
                skip_ws_comments()
                if text[i] == ";":
                    i += 1
                result[key] = value
        if text[i] == "(":
            i += 1
            items: List[Any] = []
            while True:
                skip_ws_comments()
                if i >= n or text[i] == ")":
                    i += 1
                    return items
                items.append(parse_value())
                skip_ws_comments()
                if text[i] == ",":
                    i += 1
                elif text[i] == ")":
                    i += 1
                    return items
        return parse_string()

    skip_ws_comments()
    if text[i] != "{":
        raise ValueError("root must be a dictionary")
    return parse_value()


def resolve_pbxproj_files(root: Path, objects: Dict[str, Any]) -> Tuple[List[Path], List[str]]:
    parent_of: Dict[str, str] = {}
    for oid, obj in objects.items():
        if isinstance(obj, dict) and obj.get("isa") == "PBXGroup":
            for child in obj.get("children", []) or []:
                parent_of[child] = oid

    def group_path(gid: str) -> Path:
        parts: List[str] = []
        seen = set()
        while gid and gid not in seen:
            seen.add(gid)
            obj = objects.get(gid, {})
            name = obj.get("path") or obj.get("name")
            if name and name not in {"", "<group>"}:
                parts.append(str(name))
            gid = parent_of.get(gid, "")
        return Path(*reversed(parts)) if parts else Path(".")

    existing: List[Path] = []
    missing: List[str] = []
    for oid, obj in objects.items():
        if not isinstance(obj, dict) or obj.get("isa") != "PBXFileReference":
            continue
        path_value = obj.get("path")
        if not path_value or "$(" in str(path_value):
            continue
        if obj.get("sourceTree") == "BUILT_PRODUCTS_DIR":
            continue
        parent = parent_of.get(oid)
        base = group_path(parent) if parent else Path(".")
        p = (root / base / str(path_value)).resolve()
        if p.exists():
            existing.append(p)
        else:
            missing.append(str(p.relative_to(root)))
    return existing, missing


def generate(root: Path, output: Optional[Path] = None) -> Tuple[Path, Dict[str, Any]]:
    writer = ProjectWriter(root)
    writer.collect()
    writer.build_objects()
    output = output or root / "WhaleCompat.xcodeproj" / "project.pbxproj"
    writer.write(output)

    parsed = parse_openstep(output.read_text(encoding="utf-8"))
    objects = parsed.get("objects", {})
    existing, missing = resolve_pbxproj_files(root, objects)
    sources = [f for f in writer.files if f.role == "source"]
    resources = [f for f in writer.files if f.role == "resource"]
    configs = [f for f in writer.files if f.role == "config"]
    summary = {
        "project": str(output),
        "objects": len(objects),
        "sourceFiles": len(sources),
        "resourceFiles": len(resources),
        "configFiles": len(configs),
        "existingReferencedFiles": len(existing),
        "missingReferencedFiles": missing,
        "sourceRelPaths": [f.rel for f in sources],
        "resourceRelPaths": [f.rel for f in resources],
    }
    if missing:
        # Config placeholders are intentionally generated before App owner
        # adds real files. The generator itself should not fail for those.
        hard_missing = [m for m in missing if not m.endswith(("Info.plist", ".entitlements"))]
        if hard_missing:
            raise RuntimeError("generated pbxproj references missing files: " + ", ".join(hard_missing[:20]))
    return output, summary


def main(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(description="Generate WhaleCompat.xcodeproj/project.pbxproj")
    p.add_argument("--root", type=Path, default=ROOT)
    p.add_argument("--output", type=Path, default=None)
    p.add_argument("--check", action="store_true", help="parse and validate without writing")
    p.add_argument("--json", action="store_true")
    args = p.parse_args(argv)

    if args.check:
        path = args.output or args.root / "WhaleCompat.xcodeproj" / "project.pbxproj"
        parsed = parse_openstep(path.read_text(encoding="utf-8"))
        existing, missing = resolve_pbxproj_files(args.root, parsed.get("objects", {}))
        result = {"ok": True, "objects": len(parsed.get("objects", {})), "existing": len(existing), "missing": missing}
        print(json.dumps(result, indent=2, ensure_ascii=False))
        return 0 if not missing else 1

    output, summary = generate(args.root.resolve(), args.output)
    if args.json:
        print(json.dumps(summary, indent=2, ensure_ascii=False))
    else:
        print(f"[xcodeproj] wrote {output}")
        print(f"[xcodeproj] objects={summary['objects']} sources={summary['sourceFiles']} "
              f"resources={summary['resourceFiles']} configs={summary['configFiles']}")
        if summary["missingReferencedFiles"]:
            print("[xcodeproj] note: optional App-owned files not present yet:")
            for item in summary["missingReferencedFiles"]:
                print("  - " + item)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
