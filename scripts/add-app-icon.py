#!/usr/bin/env python3
"""Adds Resources/Assets.xcassets (the AppIcon) to the Xcode project xtool generates.

`xtool dev generate-xcode-project` copies `iconPath` / `resources` into the app raw, which gives a
legacy CFBundleIconFile and no Assets.car. This puts the asset catalog in a Resources build phase and
sets ASSETCATALOG_COMPILER_APPICON_NAME, so Xcode compiles Assets.car and writes CFBundleIcons /
CFBundleIconName itself. Idempotent; run it again after regenerating the project.
Usage: scripts/add-app-icon.py [path/to/project.pbxproj]
"""
import pathlib
import sys

root = pathlib.Path(__file__).resolve().parent.parent
path = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else root / "xtool/.xtool-tmp/PaseoMobile.xcodeproj/project.pbxproj"
text = path.read_text()
if "Assets.xcassets in Resources" in text:
    print("already wired:", path)
    sys.exit(0)

FILE = "A5E7A11C0000000000000001"
BUILD = "A5E7A11C0000000000000002"
PHASE = "A5E7A11C0000000000000003"


def insert(after: str, addition: str) -> None:
    global text
    if after not in text:
        sys.exit(f"unexpected project layout: missing {after!r}")
    text = text.replace(after, after + addition, 1)


# The project sits in xtool/.xtool-tmp; SOURCE_ROOT paths are relative to it, as xtool's own are.
insert("/* Begin PBXBuildFile section */\n",
       f"\t\t{BUILD} /* Assets.xcassets in Resources */ = {{isa = PBXBuildFile; fileRef = {FILE} /* Assets.xcassets */; }};\n")
insert("/* Begin PBXFileReference section */\n",
       f"\t\t{FILE} /* Assets.xcassets */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; "
       f"name = Assets.xcassets; path = ../../Resources/Assets.xcassets; sourceTree = SOURCE_ROOT; }};\n")
insert("/* End PBXNativeTarget section */\n",
       f"\n/* Begin PBXResourcesBuildPhase section */\n\t\t{PHASE} /* Resources */ = {{\n\t\t\tisa = PBXResourcesBuildPhase;\n"
       f"\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n\t\t\t\t{BUILD} /* Assets.xcassets in Resources */,\n\t\t\t);\n"
       f"\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t}};\n/* End PBXResourcesBuildPhase section */\n")
# The app target's phases, and the main group (the first group listing the PaseoMobile folder).
insert("/* Frameworks */,\n", f"\t\t\t\t{PHASE} /* Resources */,\n")
insert("\t\t\tchildren = (\n\t\t\t\t", f"{FILE} /* Assets.xcassets */,\n\t\t\t\t")
count = text.count("\t\t\t\tINFOPLIST_FILE = PaseoMobile/Info.plist;\n")
if count != 2:
    sys.exit(f"expected the app target's Debug and Release settings, found {count}")
text = text.replace("\t\t\t\tINFOPLIST_FILE = PaseoMobile/Info.plist;\n",
                    "\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;\n"
                    "\t\t\t\tASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS = YES;\n"
                    "\t\t\t\tINFOPLIST_FILE = PaseoMobile/Info.plist;\n")
path.write_text(text)
print("wired the AppIcon asset catalog into", path)
