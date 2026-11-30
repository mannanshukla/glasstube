#!/usr/bin/env python3
"""Rebuild the Xcode project deterministically. No external project generator required."""
from pathlib import Path
import hashlib, json
root = Path(__file__).resolve().parent.parent
objects = []
def oid(key): return hashlib.sha1(key.encode()).hexdigest()[:24].upper()
def add(key, value):
    objects.append(f'{oid(key)} = {{ {value} }};')
    return oid(key)
files, builds = [], []
for file in sorted((root/'App').rglob('*.swift')):
    s = str(file.relative_to(root/'App'))
    files.append(add('file:'+s, f'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "{s}"; sourceTree = "<group>";'))
    builds.append(add('build:'+s, f'isa = PBXBuildFile; fileRef = {oid("file:"+s)};'))
asset = add('assets', 'isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = Assets.xcassets; sourceTree = "<group>";')
assetbuild = add('assetbuild', f'isa = PBXBuildFile; fileRef = {asset};')
product = add('product', 'isa = PBXFileReference; explicitFileType = wrapper.application; path = GlassTube.app; sourceTree = BUILT_PRODUCTS_DIR;')
group = add('appgroup', f'isa = PBXGroup; children = ({",".join(files+[asset])}); path = App; sourceTree = "<group>";')
products = add('products', f'isa = PBXGroup; children = ({product}); name = Products; sourceTree = "<group>";')
main = add('main', f'isa = PBXGroup; children = ({group},{products}); sourceTree = "<group>";')
package = add('aetherpackage', 'isa = XCRemoteSwiftPackageReference; repositoryURL = "https://github.com/superuser404notfound/AetherEngine.git"; requirement = {kind = exactVersion; version = 7.77.0;};')
engine = add('aetherproduct', f'isa = XCSwiftPackageProductDependency; package = {package}; productName = AetherEngine;')
enginebuild = add('aetherbuild', f'isa = PBXBuildFile; productRef = {engine};')
ytpackage = add('ytpackage', 'isa = XCLocalSwiftPackageReference; relativePath = Vendor/YouTubeKit;')
yt = add('ytproduct', f'isa = XCSwiftPackageProductDependency; productName = YouTubeKit;')
ytbuild = add('ytbuild', f'isa = PBXBuildFile; productRef = {yt};')
sp = add('sources', f'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(builds)}); runOnlyForDeploymentPostprocessing = 0;')
rp = add('resources', f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({assetbuild}); runOnlyForDeploymentPostprocessing = 0;')
fp = add('frameworks', f'isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = ({enginebuild},{ytbuild}); runOnlyForDeploymentPostprocessing = 0;')
for mode in ['Debug','Release']:
    add('proj'+mode, f'''isa = XCBuildConfiguration; name = {mode}; buildSettings = {{
        CLANG_ENABLE_MODULES = YES; SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 26.1;
        SWIFT_VERSION = 5.0; ENABLE_USER_SCRIPT_SANDBOXING = YES;
        ONLY_ACTIVE_ARCH = {"YES" if mode == "Debug" else "NO"};
        DEBUG_INFORMATION_FORMAT = {"dwarf" if mode == "Debug" else '"dwarf-with-dsym"'};
        SWIFT_OPTIMIZATION_LEVEL = "{"-Onone" if mode == "Debug" else "-O"}";
        SWIFT_ACTIVE_COMPILATION_CONDITIONS = "{"DEBUG" if mode == "Debug" else ""}";
    }};''')
    add('app'+mode, f'''isa = XCBuildConfiguration; name = {mode}; buildSettings = {{
        PRODUCT_BUNDLE_IDENTIFIER = com.becker.glasstube; PRODUCT_NAME = "$(TARGET_NAME)";
        CODE_SIGN_STYLE = Automatic; DEVELOPMENT_TEAM = ""; GENERATE_INFOPLIST_FILE = YES;
        INFOPLIST_FILE = App/Info.plist;
        INFOPLIST_KEY_CFBundleDisplayName = GlassTube;
        INFOPLIST_KEY_UILaunchScreen_Generation = YES;
        INFOPLIST_KEY_UIApplicationSceneManifest_Generation = NO;
        INFOPLIST_KEY_UISupportedInterfaceOrientations = "UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight";
        ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
        TARGETED_DEVICE_FAMILY = "1,2"; CURRENT_PROJECT_VERSION = 10; MARKETING_VERSION = 0.5.2;
        SUPPORTED_PLATFORMS = "iphoneos iphonesimulator"; SUPPORTS_MACCATALYST = NO;
        SWIFT_EMIT_LOC_STRINGS = YES; ENABLE_PREVIEWS = YES;
        LD_RUNPATH_SEARCH_PATHS = "$(inherited) @executable_path/Frameworks";
    }};''')
for scope in ['proj','app']:
    add(scope+'configs', f'isa = XCConfigurationList; buildConfigurations = ({oid(scope+"Debug")},{oid(scope+"Release")}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
target = add('target', f'isa = PBXNativeTarget; buildConfigurationList = {oid("appconfigs")}; buildPhases = ({sp},{fp},{rp}); buildRules = (); dependencies = (); packageProductDependencies = ({engine},{yt}); name = GlassTube; productName = GlassTube; productReference = {product}; productType = "com.apple.product-type.application";')
project = add('project', f'isa = PBXProject; attributes = {{ BuildIndependentTargetsInParallel = YES; LastUpgradeCheck = 2700; }}; buildConfigurationList = {oid("projconfigs")}; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; knownRegions = (en,Base); mainGroup = {main}; packageReferences = ({package},{ytpackage}); productRefGroup = {products}; projectDirPath = ""; projectRoot = ""; targets = ({target});')
(root/'GlassTube.xcodeproj/project.pbxproj').write_text('// !$*UTF8*$!\n{ archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n'+'\n'.join(objects)+f'\n}}; rootObject = {project}; }}\n')
ref = f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="GlassTube.app" BlueprintName="GlassTube" ReferencedContainer="container:GlassTube.xcodeproj"/>'
(root/'GlassTube.xcodeproj/xcshareddata/xcschemes/GlassTube.xcscheme').write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2700" version="1.3">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{ref}</BuildActionEntry></BuildActionEntries></BuildAction>
<LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" enableGPUValidationMode="1"><BuildableProductRunnable runnableDebuggingMode="0">{ref}</BuildableProductRunnable></LaunchAction>
<ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" useCustomWorkingDirectory="NO"><BuildableProductRunnable runnableDebuggingMode="0">{ref}</BuildableProductRunnable></ProfileAction>
<AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>''')
(root/'App/Assets.xcassets/Contents.json').write_text(json.dumps({'info':{'author':'xcode','version':1}}))
(root/'App/Assets.xcassets/AppIcon.appiconset/Contents.json').write_text(json.dumps({'images':[{'filename':'AppIcon.png','idiom':'universal','platform':'ios','size':'1024x1024'}],'info':{'author':'xcode','version':1}},indent=2))
