#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成 XJYGround.xcodeproj/project.pbxproj（Xcode 11.3 / objectVersion 50）

用法：在工程根目录执行 python3 tools/gen_pbxproj.py
会自动扫描 XJYGround/*.swift 与 XJYGround/Resources/* 并写入工程。
"""
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC_DIR = os.path.join(ROOT, "XJYGround")
RES_DIR = os.path.join(SRC_DIR, "Resources")
OUT = os.path.join(ROOT, "XJYGround.xcodeproj", "project.pbxproj")

swifts = sorted([f for f in os.listdir(SRC_DIR) if f.endswith(".swift")])
resources = sorted([f for f in os.listdir(RES_DIR) if not f.startswith(".")])
extra = ["Assets.xcassets", "LaunchScreen.storyboard"]

def hid(prefix, n):
    return "%s%023X" % (prefix, n)

sfile_ref, sbuild = {}, {}
for i, f in enumerate(swifts, 1):
    sfile_ref[f] = hid("6A", i)
    sbuild[f] = hid("7A", i)

rfile_ref, rbuild = {}, {}
for i, f in enumerate(resources, 1):
    rfile_ref[f] = hid("6B", i)
    rbuild[f] = hid("7B", i)

xfile_ref, xbuild = {}, {}
for i, f in enumerate(extra, 1):
    xfile_ref[f] = hid("6C", i)
    xbuild[f] = hid("7C", i)

lines = []
A = lines.append

A("// !$*UTF8*$!")
A("{")
A("\tarchiveVersion = 1;")
A("\tclasses = {")
A("\t};")
A("\tobjectVersion = 50;")
A("\tobjects = {")
A("")

A("/* Begin PBXBuildFile section */")
for f in swifts:
    A("\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };"
      % (sbuild[f], f, sfile_ref[f], f))
for f in resources:
    A("\t\t%s /* %s in Resources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };"
      % (rbuild[f], f, rfile_ref[f], f))
for f in extra:
    A("\t\t%s /* %s in Resources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };"
      % (xbuild[f], f, xfile_ref[f], f))
A("/* End PBXBuildFile section */")
A("")

A("/* Begin PBXFileReference section */")
A("\t\t3B0000000000000000000007 /* XJYGround.app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = XJYGround.app; sourceTree = BUILT_PRODUCTS_DIR; };")
for f in swifts:
    A("\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = %s; sourceTree = \"<group>\"; };"
      % (sfile_ref[f], f, f))
for f in resources:
    ext = os.path.splitext(f)[1].lower()
    kind = {".png": "image.png", ".jpg": "image.jpeg", ".mp3": "audio.mp3", ".wav": "audio.wav",
            ".aac": "audio.aac", ".json": "text.json", ".ttf": "file"}.get(ext, "file")
    A("\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = %s; path = %s; sourceTree = \"<group>\"; };"
      % (rfile_ref[f], f, kind, f))
for f in extra:
    if f.endswith(".xcassets"):
        A("\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = %s; sourceTree = \"<group>\"; };"
          % (xfile_ref[f], f, f))
    elif f.endswith(".storyboard"):
        A("\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = file.storyboard; path = %s; sourceTree = \"<group>\"; };"
          % (xfile_ref[f], f, f))
    else:
        A("\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = file; path = %s; sourceTree = \"<group>\"; };"
          % (xfile_ref[f], f, f))
A("\t\t6D0000000000000000000001 /* Info.plist */ = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = Info.plist; sourceTree = \"<group>\"; };")
A("/* End PBXFileReference section */")
A("")

A("/* Begin PBXFrameworksBuildPhase section */")
A("\t\t4B0000000000000000000009 /* Frameworks */ = {")
A("\t\t\tisa = PBXFrameworksBuildPhase;")
A("\t\t\tbuildActionMask = 2147483647;")
A("\t\t\tfiles = (")
A("\t\t\t);")
A("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
A("\t\t};")
A("/* End PBXFrameworksBuildPhase section */")
A("")

A("/* Begin PBXGroup section */")
A("\t\t2A0000000000000000000002 = {")
A("\t\t\tisa = PBXGroup;")
A("\t\t\tchildren = (")
A("\t\t\t\t2E0000000000000000000003 /* XJYGround */,")
A("\t\t\t\t2D0000000000000000000005 /* Products */,")
A("\t\t\t);")
A("\t\t\tsourceTree = \"<group>\";")
A("\t\t};")
A("\t\t2E0000000000000000000003 /* XJYGround */ = {")
A("\t\t\tisa = PBXGroup;")
A("\t\t\tchildren = (")
for f in swifts:
    A("\t\t\t\t%s /* %s */," % (sfile_ref[f], f))
A("\t\t\t\t6D0000000000000000000001 /* Info.plist */,")
A("\t\t\t\t%s /* LaunchScreen.storyboard */," % xfile_ref["LaunchScreen.storyboard"])
A("\t\t\t\t%s /* Assets.xcassets */," % xfile_ref["Assets.xcassets"])
A("\t\t\t\t2F0000000000000000000004 /* Resources */,")
A("\t\t\t);")
A("\t\t\tpath = XJYGround;")
A("\t\t\tsourceTree = \"<group>\";")
A("\t\t};")
A("\t\t2F0000000000000000000004 /* Resources */ = {")
A("\t\t\tisa = PBXGroup;")
A("\t\t\tchildren = (")
for f in resources:
    A("\t\t\t\t%s /* %s */," % (rfile_ref[f], f))
A("\t\t\t);")
A("\t\t\tpath = Resources;")
A("\t\t\tsourceTree = \"<group>\";")
A("\t\t};")
A("\t\t2D0000000000000000000005 /* Products */ = {")
A("\t\t\tisa = PBXGroup;")
A("\t\t\tchildren = (")
A("\t\t\t\t3B0000000000000000000007 /* XJYGround.app */,")
A("\t\t\t);")
A("\t\t\tname = Products;")
A("\t\t\tsourceTree = \"<group>\";")
A("\t\t};")
A("/* End PBXGroup section */")
A("")

A("/* Begin PBXNativeTarget section */")
A("\t\t3A0000000000000000000006 /* XJYGround */ = {")
A("\t\t\tisa = PBXNativeTarget;")
A("\t\t\tbuildConfigurationList = 5B000000000000000000000C /* Build configuration list for PBXNativeTarget \"XJYGround\" */;")
A("\t\t\tbuildPhases = (")
A("\t\t\t\t4A0000000000000000000008 /* Sources */,")
A("\t\t\t\t4B0000000000000000000009 /* Frameworks */,")
A("\t\t\t\t4C000000000000000000000A /* Resources */,")
A("\t\t\t);")
A("\t\t\tbuildRules = (")
A("\t\t\t);")
A("\t\t\tdependencies = (")
A("\t\t\t);")
A("\t\t\tname = XJYGround;")
A("\t\t\tproductName = XJYGround;")
A("\t\t\tproductReference = 3B0000000000000000000007 /* XJYGround.app */;")
A("\t\t\tproductType = \"com.apple.product-type.application\";")
A("\t\t};")
A("/* End PBXNativeTarget section */")
A("")

A("/* Begin PBXProject section */")
A("\t\t1A0000000000000000000001 /* Project object */ = {")
A("\t\t\tisa = PBXProject;")
A("\t\t\tattributes = {")
A("\t\t\t\tLastUpgradeCheck = 1130;")
A("\t\t\t\tTargetAttributes = {")
A("\t\t\t\t\t3A0000000000000000000006 = {")
A("\t\t\t\t\t\tCreatedOnToolsVersion = 11.3;")
A("\t\t\t\t\t};")
A("\t\t\t\t};")
A("\t\t\t};")
A("\t\t\tbuildConfigurationList = 5A000000000000000000000B /* Build configuration list for PBXProject \"XJYGround\" */;")
A("\t\t\tcompatibilityVersion = \"Xcode 9.3\";")
A("\t\t\tdevelopmentRegion = en;")
A("\t\t\thasScannedForEncodings = 0;")
A("\t\t\tknownRegions = (")
A("\t\t\t\ten,")
A("\t\t\t\tBase,")
A("\t\t\t\t\"zh-Hans\",")
A("\t\t\t);")
A("\t\t\tmainGroup = 2A0000000000000000000002;")
A("\t\t\tproductRefGroup = 2D0000000000000000000005 /* Products */;")
A("\t\t\tprojectDirPath = \"\";")
A("\t\t\tprojectRoot = \"\";")
A("\t\t\ttargets = (")
A("\t\t\t\t3A0000000000000000000006 /* XJYGround */,")
A("\t\t\t);")
A("\t\t};")
A("/* End PBXProject section */")
A("")

A("/* Begin PBXResourcesBuildPhase section */")
A("\t\t4C000000000000000000000A /* Resources */ = {")
A("\t\t\tisa = PBXResourcesBuildPhase;")
A("\t\t\tbuildActionMask = 2147483647;")
A("\t\t\tfiles = (")
for f in extra:
    A("\t\t\t\t%s /* %s in Resources */," % (xbuild[f], f))
for f in resources:
    A("\t\t\t\t%s /* %s in Resources */," % (rbuild[f], f))
A("\t\t\t);")
A("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
A("\t\t};")
A("/* End PBXResourcesBuildPhase section */")
A("")

A("/* Begin PBXSourcesBuildPhase section */")
A("\t\t4A0000000000000000000008 /* Sources */ = {")
A("\t\t\tisa = PBXSourcesBuildPhase;")
A("\t\t\tbuildActionMask = 2147483647;")
A("\t\t\tfiles = (")
for f in swifts:
    A("\t\t\t\t%s /* %s in Sources */," % (sbuild[f], f))
A("\t\t\t);")
A("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
A("\t\t};")
A("/* End PBXSourcesBuildPhase section */")
A("")

A("/* Begin XCBuildConfiguration section */")
A("""\t\t5C000000000000000000000D /* Debug */ = {
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ANALYZER_NONNULL = YES;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;
\t\t\t\tCLANG_WARN_BOOL_CONVERSION = YES;
\t\t\t\tCLANG_WARN_EMPTY_BODY = YES;
\t\t\t\tCLANG_WARN_UNREACHABLE_CODE = YES;
\t\t\t\tCOPY_PHASE_STRIP = NO;
\t\t\t\tENABLE_STRICT_OBJC_MSGSEND = YES;
\t\t\t\tGCC_C_LANGUAGE_STANDARD = gnu11;
\t\t\t\tGCC_NO_COMMON_BLOCKS = YES;
\t\t\t\tGCC_WARN_UNINITIALIZED_AUTOS = YES;
\t\t\t\tGCC_WARN_UNUSED_FUNCTION = YES;
\t\t\t\tGCC_WARN_UNUSED_VARIABLE = YES;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 13.0;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t\tDEBUG_INFORMATION_FORMAT = dwarf;
\t\t\t\tENABLE_TESTABILITY = YES;
\t\t\t\tGCC_DYNAMIC_NO_PIC = NO;
\t\t\t\tGCC_OPTIMIZATION_LEVEL = 0;
\t\t\t\tGCC_PREPROCESSOR_DEFINITIONS = (
\t\t\t\t\t"DEBUG=1",
\t\t\t\t\t"$(inherited)",
\t\t\t\t);
\t\t\t\tMTL_ENABLE_DEBUG_INFO = INCLUDE_SOURCE;
\t\t\t\tONLY_ACTIVE_ARCH = YES;
\t\t\t\tSWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;
\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-Onone";
\t\t\t};
\t\t\tname = Debug;
\t\t};""")
A("""\t\t5D000000000000000000000E /* Release */ = {
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ANALYZER_NONNULL = YES;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;
\t\t\t\tCLANG_WARN_BOOL_CONVERSION = YES;
\t\t\t\tCLANG_WARN_EMPTY_BODY = YES;
\t\t\t\tCLANG_WARN_UNREACHABLE_CODE = YES;
\t\t\t\tCOPY_PHASE_STRIP = NO;
\t\t\t\tENABLE_STRICT_OBJC_MSGSEND = YES;
\t\t\t\tGCC_C_LANGUAGE_STANDARD = gnu11;
\t\t\t\tGCC_NO_COMMON_BLOCKS = YES;
\t\t\t\tGCC_WARN_UNINITIALIZED_AUTOS = YES;
\t\t\t\tGCC_WARN_UNUSED_FUNCTION = YES;
\t\t\t\tGCC_WARN_UNUSED_VARIABLE = YES;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 13.0;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t\tDEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";
\t\t\t\tMTL_ENABLE_DEBUG_INFO = NO;
\t\t\t\tSWIFT_COMPILATION_MODE = wholemodule;
\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-O";
\t\t\t\tVALIDATE_PRODUCT = YES;
\t\t\t};
\t\t\tname = Release;
\t\t};""")
for name, cid in (("Debug", "5E000000000000000000000F"), ("Release", "5F0000000000000000000010")):
    A("""\t\t%s /* %s */ = {
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tCURRENT_PROJECT_VERSION = 1;
\t\t\t\tENABLE_BITCODE = NO;
\t\t\t\tINFOPLIST_FILE = XJYGround/Info.plist;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 13.0;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/Frameworks",
\t\t\t\t);
\t\t\t\tMARKETING_VERSION = 1.0;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.xjy.xjyground;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t};
\t\t\tname = %s;
\t\t};""" % (cid, name, name))
A("/* End XCBuildConfiguration section */")
A("")

A("/* Begin XCConfigurationList section */")
A("""\t\t5A000000000000000000000B /* Build configuration list for PBXProject "XJYGround" */ = {
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t5C000000000000000000000D /* Debug */,
\t\t\t\t5D000000000000000000000E /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t};""")
A("""\t\t5B000000000000000000000C /* Build configuration list for PBXNativeTarget "XJYGround" */ = {
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t5E000000000000000000000F /* Debug */,
\t\t\t\t5F0000000000000000000010 /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t};""")
A("/* End XCConfigurationList section */")
A("")
A("\t};")
A("\trootObject = 1A0000000000000000000001 /* Project object */;")
A("}")

os.makedirs(os.path.dirname(OUT), exist_ok=True)
with open(OUT, "w", encoding="utf-8") as fh:
    fh.write("\n".join(lines) + "\n")

print("生成 %s：%d 个 swift，%d 个资源" % (OUT, len(swifts), len(resources) + len(extra)))
