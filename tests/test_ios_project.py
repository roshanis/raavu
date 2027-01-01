"""The iPhone app's project files keep personal settings out of the repository (docs/IPHONE.md)."""
import json
import os
import plistlib
import re
import shutil
import struct
import subprocess
import sys
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(HERE / "tools"))
import make_ios_local_config as M  # noqa: E402

PBXPROJ = HERE / "ios" / "RingDiary" / "RingDiary.xcodeproj" / "project.pbxproj"
SHARED = HERE / "ios" / "RingDiary" / "Config" / "Shared.xcconfig"
INFO = HERE / "ios" / "RingDiary" / "Config" / "Info.plist"
APP = HERE / "ios" / "RingDiary" / "RingDiary"
ENTITLEMENTS = APP / "RingDiary.entitlements"
SCREENSHOTS = HERE / "tools" / "ios_screenshots.sh"
CONFIG = HERE / "ios" / "RingDiary" / "Config"
WIDGET_DIR = HERE / "ios" / "RingDiary" / "RingWidget"
SHARED_DIR = HERE / "ios" / "RingDiary" / "Shared"   # SwiftUI files compiled into both the app and the widget
WIDGET_PLIST = CONFIG / "RingWidget-Info.plist"
WIDGET_ENTITLEMENTS = CONFIG / "RingWidget.entitlements"
WIDGET_CORE = HERE / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "Widget.swift"
# The widget joins the app's own keychain group: the team id, a dot and the app's bundle id, filled in at build
# time when a team is set.
KEYCHAIN_GROUP = {"keychain-access-groups": ["$(AppIdentifierPrefix)$(RING_APP_ID)"]}
# Every key the app's entitlements may hold, for every feature. Each feature's own test checks its keys and values.
APP_ENTITLEMENT_KEYS = {"com.apple.developer.healthkit", "com.apple.developer.healthkit.access"}


def _widget_swift():
    """The widget's Swift files: its own folder and the shared folder."""
    return [*sorted(WIDGET_DIR.glob("*.swift")), *sorted(SHARED_DIR.glob("*.swift"))]


def _objects(text, isa):
    """{id: body} of every object of one isa in the project file."""
    return {m.group(1): m.group(2) for m in
            re.finditer(r"^\t\t(\w{24}) (?:/\* [^*]* \*/ )?= \{\n\t\t\tisa = %s;\n(.*?)^\t\t\};" % isa,
                        text, re.M | re.S)}


def _target(text, name):
    """The body of the native target called `name`."""
    found = [body for body in _objects(text, "PBXNativeTarget").values() if f"\n\t\t\tname = {name};\n" in body]
    assert len(found) == 1, name
    return found[0]


def _configurations(text, target):
    """The build settings of the target's Debug and Release configurations, by name."""
    body = _target(text, target)
    listed = re.search(r"buildConfigurationList = (\w{24}) ", body).group(1)
    lists = _objects(text, "XCConfigurationList")
    ids = re.findall(r"(\w{24}) /\* \w+ \*/,", re.search(r"buildConfigurations = \((.*?)\);", lists[listed],
                                                             re.S).group(1))
    configs = _objects(text, "XCBuildConfiguration")
    return {re.search(r"\bname = (\w+);", configs[i]).group(1): configs[i] for i in ids}


def test_default_iphone_icon_is_a_1024_square_rgb_png():
    catalog = APP / "Assets.xcassets" / "AppIcon.appiconset"
    images = json.loads((catalog / "Contents.json").read_text())["images"]
    icon = next(item for item in images if item["platform"] == "ios"
                and item["idiom"] == "universal" and not item.get("appearances"))
    assert icon["size"] == "1024x1024"
    with (catalog / icon["filename"]).open("rb") as png:
        assert png.read(16) == b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR"
        width, height, depth, color_type = struct.unpack(">IIBB", png.read(10))
    assert (width, height) == (1024, 1024)
    assert (depth, color_type) == (8, 2)  # 8-bit RGB without an alpha channel


def test_project_file_holds_no_team_or_bundle_id():
    text = PBXPROJ.read_text()
    assert "DEVELOPMENT_TEAM" not in text, "choose the team in Local.xcconfig, not in Xcode's Signing tab"
    assert "PRODUCT_BUNDLE_IDENTIFIER" not in text
    assert "/Users/" not in text


def test_project_file_holds_no_bundle_or_team_id_anywhere():
    text = PBXPROJ.read_text()
    # No reverse-DNS bundle id written out (the Simulator one lives in Shared.xcconfig only) and no
    # ten-character team id next to a team key.
    assert not re.search(r"\b(com|local|org|net)\.(?!apple\.)[A-Za-z0-9-]+\.[A-Za-z0-9.-]+", text)
    assert not re.search(r"(?i)team\w*\s*=\s*[A-Z0-9]{10}\b", text)
    for path in [INFO, WIDGET_PLIST, ENTITLEMENTS, WIDGET_ENTITLEMENTS, *sorted(APP.glob("*.swift")), *_widget_swift()]:
        body = path.read_text()
        assert "DEVELOPMENT_TEAM" not in body and "PRODUCT_BUNDLE_IDENTIFIER" not in body, path.name
        assert not re.search(r"\b(com|local)\.(example|ringdiary)\.", body), path.name


def test_the_app_links_ringkit_and_ringsync_from_the_local_package():
    text = PBXPROJ.read_text()
    assert re.search(r"isa = XCLocalSwiftPackageReference;\s*relativePath = \.\./RingKit;", text)
    assert re.search(r"isa = XCLocalSwiftPackageReference;\s*relativePath = \.\./RingDiaryCore;", text)
    assert text.count("INFOPLIST_FILE = Config/Info.plist;") == 2   # Debug and Release
    # The app target itself links each product: one of its own package products, with a build file in its
    # own Frameworks phase. Scoped to the app, so the widget's copies of RingDiaryCore cannot stand in.
    app = _target(text, "RingDiary")
    products = {name: dep for dep, name in re.findall(
        r"(\w{24}) /\* (\w+) \*/,", re.search(r"packageProductDependencies = \((.*?)\);", app, re.S).group(1))}
    phases = re.findall(r"(\w{24}) /\* Frameworks \*/,", re.search(r"buildPhases = \((.*?)\);", app, re.S).group(1))
    assert len(phases) == 1
    frameworks = _objects(text, "PBXFrameworksBuildPhase")[phases[0]]
    deps = _objects(text, "XCSwiftPackageProductDependency")
    for product in ("RingKit", "RingSync", "RingDiaryCore", "RingHealth", "RingReport"):
        dep = products.get(product)
        assert dep in deps and f"productName = {product};" in deps[dep], product
        build = re.search(r"(\w{24}) /\* %s in Frameworks \*/ = \{isa = PBXBuildFile; productRef = %s " % (product, dep),
                          text)
        assert build, product
        assert f"{build.group(1)} /* {product} in Frameworks */," in frameworks, product


def test_info_plist_has_the_bluetooth_and_background_keys():
    info = plistlib.loads(INFO.read_bytes())
    assert info["NSBluetoothAlwaysUsageDescription"] == (
        "Raavu reads your ring's data over Bluetooth to work out your scores on this phone.")
    assert info["UIBackgroundModes"] == ["bluetooth-central", "fetch"]
    ids = info["BGTaskSchedulerPermittedIdentifiers"]
    assert ids == ["ringdiary.morning-sync"]
    # The same identifier the app registers and schedules.
    assert 'refreshTaskID = "ringdiary.morning-sync"' in (APP / "RingSyncModel.swift").read_text()
    # Only these keys, and the launch screen's colour (tests/test_app_colours.py): anything else belongs in
    # the project's INFOPLIST_KEY settings.
    assert set(info) == {"NSBluetoothAlwaysUsageDescription", "UIBackgroundModes",
                         "BGTaskSchedulerPermittedIdentifiers", "UILaunchScreen",
                         "NSHealthShareUsageDescription", "NSHealthUpdateUsageDescription",
                         "NSFaceIDUsageDescription", "NSMicrophoneUsageDescription"}
    # Both Health usage texts are set (HealthKit stops an app that asks without them), word for word.
    assert info["NSHealthShareUsageDescription"] == (
        "After you turn this on in Raavu's settings, Raavu reads a day's workouts and their heart rate from Health "
        "when you open that day's Activity card, and shows the ones recorded on your Apple Watch. It keeps no copy.")
    assert info["NSHealthUpdateUsageDescription"] == (
        "Raavu writes your ring's sleep and steps to the Health app on this iPhone, "
        "only after you turn this on in Raavu's settings.")


def test_app_entitlements_hold_healthkit():
    # Apple Health's own key: HealthKit, which a free Apple ID may use, and no clinical-records access.
    entitlements = plistlib.loads(ENTITLEMENTS.read_bytes())
    assert entitlements["com.apple.developer.healthkit"] is True
    assert "com.apple.developer.healthkit.access" not in entitlements


def test_the_app_needs_no_sharing_entitlement():
    # The widget joins the app's own default keychain group, which every app has, so the app's entitlements
    # hold no group of any kind. A keychain group here would also change where the app's entry lands.
    entitlements = plistlib.loads(ENTITLEMENTS.read_bytes())
    assert "com.apple.security.application-groups" not in entitlements
    assert "keychain-access-groups" not in entitlements
    body = ENTITLEMENTS.read_text()
    assert "application-groups" not in body and "keychain-access-groups" not in body


def test_app_entitlements_stay_within_the_allow_list():
    # One entitlements file for the app, shared by every feature that adds a key: only keys from the list, no
    # team, no bundle id written out, and no build setting.
    entitlements = plistlib.loads(ENTITLEMENTS.read_bytes())
    assert set(entitlements) <= APP_ENTITLEMENT_KEYS
    body = ENTITLEMENTS.read_text()
    assert not re.search(r"\b[A-Z0-9]{10}\b", body), "looks like a team id"
    assert "DEVELOPMENT_TEAM" not in body and "PRODUCT_BUNDLE_IDENTIFIER" not in body
    assert "$(" not in body
    assert not re.search(r"\b(com|local)\.(example|ringdiary)\.", body)
    # Both of the app's build configurations name it, and no other configuration does.
    text = PBXPROJ.read_text()
    setting = "CODE_SIGN_ENTITLEMENTS = RingDiary/RingDiary.entitlements;"
    assert text.count(setting) == 2
    app = _configurations(text, "RingDiary")
    assert sorted(app) == ["Debug", "Release"]
    blocks = re.findall(r"isa = XCBuildConfiguration;(.*?)\bname = (\w+);", text, re.S)
    for body, name in blocks:   # the app target's two, and not the project's or the widget's
        assert (setting in body) == ("INFOPLIST_FILE = Config/Info.plist;" in body), name
    assert all(setting in body for body in app.values())
    # The app's path, read from the project file, is relative to the project's folder and names the file, which
    # sits inside the app's synchronized folder. The widget's is its own file in Config/.
    paths = set(re.findall(r"CODE_SIGN_ENTITLEMENTS = (\S+);", text))
    assert {PBXPROJ.parent.parent / p for p in paths} == {ENTITLEMENTS, WIDGET_ENTITLEMENTS}
    assert text.count("CODE_SIGN_ENTITLEMENTS") == 4
    assert re.search(r"isa = PBXFileSystemSynchronizedRootGroup;.*?path = RingDiary;", text, re.S)
    # It is in no build phase: the folder's exception set keeps it out of the target.
    assert "RingDiary.entitlements in " not in text
    exception = re.search(r"isa = PBXFileSystemSynchronizedBuildFileExceptionSet;\s*membershipExceptions = \("
                          r"\s*RingDiary\.entitlements,\s*\);\s*target = 7A0000000000000000000008 /\* RingDiary \*/;",
                          text)
    assert exception
    assert text.count("RingDiary.entitlements") == 3   # the two settings and the exception


def test_widget_entitlements_are_exact():
    # The widget joins the app's own keychain group (the team id plus the app's bundle id, filled in at build
    # time when a team is set), and its Data Protection is Complete, so WidgetKit gives it no time to run on a
    # locked phone and shows the placeholder (the design's choice A).
    assert plistlib.loads(WIDGET_ENTITLEMENTS.read_bytes()) == {
        **KEYCHAIN_GROUP, "com.apple.developer.default-data-protection": "NSFileProtectionComplete"}
    body = WIDGET_ENTITLEMENTS.read_text()
    assert not re.search(r"\b[A-Z0-9]{10}\b", body), "looks like a team id"
    assert re.findall(r"\$\([^)]*\)", body) == ["$(AppIdentifierPrefix)", "$(RING_APP_ID)"]
    assert body.count("$(") == 2
    assert "DEVELOPMENT_TEAM" not in body and "PRODUCT_BUNDLE_IDENTIFIER" not in body
    assert "application-groups" not in body
    text = PBXPROJ.read_text()
    setting = "CODE_SIGN_ENTITLEMENTS = Config/RingWidget.entitlements;"
    assert text.count(setting) == 2
    widget = _configurations(text, "RingWidget")
    assert sorted(widget) == ["Debug", "Release"]
    assert all(setting in body for body in widget.values())
    # Outside every synchronized folder, so it is never copied into a target as a resource.
    group = _objects(text, "PBXGroup")["7A0000000000000000000006"]
    assert "7A0000000000000000000023 /* RingWidget.entitlements */," in group
    assert "RingWidget.entitlements in " not in text


def test_widget_target_is_an_embedded_app_extension():
    text = PBXPROJ.read_text()
    widget = _target(text, "RingWidget")
    assert 'productType = "com.apple.product-type.app-extension";' in widget
    assert "productReference = 7A000000000000000000001E /* RingWidget.appex */;" in widget
    assert re.search(r"fileSystemSynchronizedGroups = \(\s*7A000000000000000000001F /\* RingWidget \*/,\s*"
                     r"7A0000000000000000000020 /\* Shared \*/,\s*\);", widget)
    assert ('7A000000000000000000001E /* RingWidget.appex */ = {isa = PBXFileReference; explicitFileType = '
            '"wrapper.app-extension"; includeInIndex = 0; path = RingWidget.appex; sourceTree = BUILT_PRODUCTS_DIR; };'
            ) in text
    # The app copies it into its PlugIns folder (dstSubfolderSpec 13) and builds it first.
    copies = _objects(text, "PBXCopyFilesBuildPhase")
    assert list(copies) == ["7A0000000000000000000027"]
    phase = copies["7A0000000000000000000027"]
    assert "dstSubfolderSpec = 13;" in phase and 'name = "Embed Foundation Extensions";' in phase
    assert re.search(r"files = \(\s*7A0000000000000000000026 /\* RingWidget\.appex in Embed Foundation Extensions \*/,"
                     r"\s*\);", phase)
    assert ("7A0000000000000000000026 /* RingWidget.appex in Embed Foundation Extensions */ = {isa = PBXBuildFile; "
            "fileRef = 7A000000000000000000001E /* RingWidget.appex */; settings = {ATTRIBUTES = (RemoveHeadersOnCopy, ); "
            "}; };") in text
    app = _target(text, "RingDiary")
    assert "7A0000000000000000000027 /* Embed Foundation Extensions */," in app
    assert re.search(r"dependencies = \(\s*7A0000000000000000000029 /\* PBXTargetDependency \*/,\s*\);", app)
    dependency = _objects(text, "PBXTargetDependency")["7A0000000000000000000029"]
    assert "target = 7A000000000000000000002A /* RingWidget */;" in dependency
    assert "targetProxy = 7A0000000000000000000028 /* PBXContainerItemProxy */;" in dependency
    proxy = _objects(text, "PBXContainerItemProxy")["7A0000000000000000000028"]
    assert "remoteGlobalIDString = 7A000000000000000000002A;" in proxy and "remoteInfo = RingWidget;" in proxy
    # Both targets are in the project, the app first.
    targets = re.search(r"\btargets = \((.*?)\);", text, re.S).group(1)
    assert re.findall(r"(\w{24}) /\* (\w+) \*/,", targets) == [("7A0000000000000000000008", "RingDiary"),
                                                                ("7A000000000000000000002A", "RingWidget")]
    # The versions match the app's, or Xcode warns that they differ.
    for config in [*_configurations(text, "RingDiary").values(), *_configurations(text, "RingWidget").values()]:
        assert "CURRENT_PROJECT_VERSION = 1;" in config and "MARKETING_VERSION = 0.7.4;" in config
    for config in _configurations(text, "RingWidget").values():
        assert "APPLICATION_EXTENSION_API_ONLY = YES;" in config and "SKIP_INSTALL = YES;" in config
        assert 'INFOPLIST_FILE = "Config/RingWidget-Info.plist";' in config


def test_widget_links_only_ringdiarycore():
    # The widget can never open the ring's database or reach the ring: it links RingDiaryCore and nothing else,
    # through its package products and through its Frameworks phase.
    text = PBXPROJ.read_text()
    widget = _target(text, "RingWidget")
    products = re.search(r"packageProductDependencies = \((.*?)\);", widget, re.S).group(1)
    assert re.findall(r"(\w{24}) /\* (\w+) \*/,", products) == [("7A0000000000000000000025", "RingDiaryCore")]
    assert re.search(r"7A0000000000000000000025 /\* RingDiaryCore \*/ = \{\s*isa = XCSwiftPackageProductDependency;"
                     r"\s*productName = RingDiaryCore;\s*\};", text)
    phases = re.findall(r"(\w{24}) /\* (\w+) \*/,", re.search(r"buildPhases = \((.*?)\);", widget, re.S).group(1))
    assert [name for _, name in phases] == ["Sources", "Frameworks", "Resources"]
    frameworks = _objects(text, "PBXFrameworksBuildPhase")[phases[1][0]]
    assert re.findall(r"(\w{24}) /\* ([^*]+) \*/,", frameworks) == [
        ("7A0000000000000000000024", "RingDiaryCore in Frameworks")]
    assert ("7A0000000000000000000024 /* RingDiaryCore in Frameworks */ = {isa = PBXBuildFile; "
            "productRef = 7A0000000000000000000025 /* RingDiaryCore */; };") in text
    for phase in (phases[0][0], phases[2][0]):   # nothing added to Sources or Resources by hand
        assert re.search(r"files = \(\s*\);", _objects(text, "PBXSourcesBuildPhase").get(phase)
                         or _objects(text, "PBXResourcesBuildPhase")[phase])


def test_every_folder_and_file_the_project_names_exists():
    # A synchronized folder or a file reference with nothing on disk would leave Xcode a red entry.
    text = PBXPROJ.read_text()
    folders = [re.search(r"\bpath = (\S+);", body).group(1)
               for body in _objects(text, "PBXFileSystemSynchronizedRootGroup").values()]
    assert sorted(folders) == ["RingDiary", "RingWidget", "Shared"]
    for folder in folders:
        assert any((PBXPROJ.parent.parent / folder).glob("*.swift")), folder
    config = re.findall(r"/\* ([^*]+) \*/,", _objects(text, "PBXGroup")["7A0000000000000000000006"])
    assert config == ["Shared.xcconfig", "Info.plist", "RingWidget-Info.plist", "RingWidget.entitlements"]
    for name in config:
        assert (CONFIG / name).is_file(), name


def test_widget_bundle_id_is_derived_not_written():
    # The widget's id is the app's plus ".widget", and the app's stays exactly RING_BUNDLE_ID.
    text = PBXPROJ.read_text()
    assert text.count("RING_BUNDLE_SUFFIX = .widget;") == 2
    for config in _configurations(text, "RingWidget").values():
        assert "RING_BUNDLE_SUFFIX = .widget;" in config
    for config in _configurations(text, "RingDiary").values():
        assert "RING_BUNDLE_SUFFIX" not in config
    shared = SHARED.read_text()
    assert re.search(r"^RING_BUNDLE_SUFFIX =\s*$", shared, re.M)
    assert re.search(r"^RING_APP_ID = \$\(RING_BUNDLE_ID\)\$\(RING_PRETEND_\$\(CONFIGURATION\)\)$", shared, re.M)
    assert re.search(r"^PRODUCT_BUNDLE_IDENTIFIER = \$\(RING_APP_ID\)\$\(RING_BUNDLE_SUFFIX\)$", shared, re.M)
    # Only a Debug build for the Simulator gets another id, so its pretend rings never share a real app's data.
    assert re.findall(r"^RING_PRETEND.*$", shared, re.M) == ["RING_PRETEND_Debug[sdk=iphonesimulator*] = .pretend"]
    # The suffix RingDiaryCore names for the widget's id is the one the project adds.
    assert 'public static let extensionSuffix = ".widget"' in WIDGET_CORE.read_text()


def test_widget_info_plist_has_only_the_widgetkit_extension_point():
    assert plistlib.loads(WIDGET_PLIST.read_bytes()) == {
        "NSExtension": {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"}}


def test_widget_sources_never_touch_the_ring_or_its_database():
    files = _widget_swift()
    assert [p.name for p in files if p.parent == WIDGET_DIR] == ["RingWidget.swift", "ScoresProvider.swift",
                                                                 "WidgetRoot.swift"]
    assert [p.name for p in files if p.parent == SHARED_DIR] == ["AccessoryFaces.swift", "Palette.swift", "ScoreArc.swift",
                                                                 "WidgetFaces.swift", "WidgetKeychain.swift"]
    for path in files:
        code = "\n".join(line.split("//", 1)[0] for line in path.read_text().splitlines())
        for word in ("ring.db", "RingHistory", "PhoneRingStore", "import RingKit", "import RingSync", "SQLite",
                     "CoreBluetooth", "UserDefaults(", "URLSession"):
            assert word not in code, f"{path.name}: {word}"
    imports = re.findall(r"^\s*import\s+(\w+)", (WIDGET_DIR / "RingWidget.swift").read_text(), re.M)
    assert sorted(imports) == ["RingDiaryCore", "SwiftUI", "WidgetKit"]
    # Every file of the widget and the shared folder imports only these (the shared files compile into both), and
    # only the keychain read imports Security.
    for path in files:
        imports = set(re.findall(r"^\s*import\s+(\w+)", path.read_text(), re.M))
        allowed = {"Foundation", "RingDiaryCore", "SwiftUI", "UIKit", "WidgetKit"}
        if path.name == "WidgetKeychain.swift":
            allowed = {"Foundation", "RingDiaryCore", "Security"}
        assert imports <= allowed, path.name


def test_the_widget_kind_is_pinned():
    assert 'public static let widgetKind = "ringdiary.scores"' in WIDGET_CORE.read_text()
    code = (WIDGET_DIR / "RingWidget.swift").read_text()
    assert "StaticConfiguration(kind: WidgetShare.widgetKind," in code
    assert "ringdiary.scores" not in code
    # Exactly five sizes: small and medium on the Home Screen, and the three Lock Screen sizes.
    families = re.findall(r"\.supportedFamilies\(\[([^\]]*)\]\)", code)
    assert len(families) == 1
    assert [f.strip() for f in families[0].split(",")] == [".systemSmall", ".systemMedium", ".accessoryCircular",
                                                            ".accessoryRectangular", ".accessoryInline"]


def test_each_family_has_its_face():
    # The widget maps each family it supports to its face, and the Lock Screen faces take every text and every
    # choice of text from RingDiaryCore (WidgetAccessory, tested on Linux).
    root = _code(WIDGET_DIR / "WidgetRoot.swift")
    size = _body(root, "private var size: FaceSize")
    for family, face in ((".systemMedium", ".medium"), (".accessoryCircular", ".circular"),
                         (".accessoryRectangular", ".rectangular"), (".accessoryInline", ".inline")):
        assert f"case {family}: return {face}" in size, family
    assert "default: return .small" in size
    assert "size: size, accented: renderingMode == .accented" in root
    faces = _code(SHARED_DIR / "WidgetFaces.swift")
    assert "case small, medium, circular, rectangular, inline" in faces
    for face in ("circular", "rectangular", "inline"):
        assert f"AccessoryFace(state: state, expiry: expiry, face: .{face})" in faces, face
    accessory = _code(SHARED_DIR / "AccessoryFaces.swift")
    for call in ("WidgetAccessory.circular(shownState)",
                 "WidgetAccessory.rectangular(shownState, shownExpiry, locale: locale)",
                 "WidgetAccessory.inline(shownState, shownExpiry, locale: locale)",
                 "WidgetAccessory.spoken(face, shownState, shownExpiry, calendar: calendar,\n"
                 "                                                       locale: locale)"):
        assert accessory.count(call) == 1, call
    # When iOS hides the face, it draws the placeholder's state (nil) and no expiry, so the gauge is empty and no
    # number shows; the face is marked privacy sensitive. The entry's own state and expiry are read nowhere else.
    assert "@Environment(\\.redactionReasons) private var redactionReasons" in accessory
    assert "private var scoresHidden: Bool { !redactionReasons.isEmpty }" in accessory
    assert "private var shownState: WidgetState? { scoresHidden ? nil : state }" in accessory
    assert "private var shownExpiry: WidgetExpiry? { scoresHidden ? nil : expiry }" in accessory
    assert len(re.findall(r"\bstate\b", accessory)) == 2 and len(re.findall(r"\bexpiry\b", accessory)) == 2
    assert ".dynamicTypeSize(...DynamicTypeSize.xLarge)\n            .privacySensitive()" in accessory
    # One VoiceOver element per face.
    assert ".accessibilityElement(children: .ignore)" in accessory
    # The Lock Screen sizes are fixed, so all three faces cap their text size at xLarge, where a header and two
    # rows fit the 72pt rectangular height of the smaller phones.
    assert accessory.count(".dynamicTypeSize(") == 1
    assert "content\n            .dynamicTypeSize(...DynamicTypeSize.xLarge)" in _body(accessory, "var body: some View")
    # The round face is the system's capacity gauge, which draws its track and arc for the Lock Screen's vibrant
    # mode; the faces set no colour of their own, so the Lock Screen's one colour reads them.
    assert ".gaugeStyle(.accessoryCircularCapacity)" in accessory and "AccessoryWidgetBackground()" in accessory
    for word in ("foregroundStyle", "Color", "Metric.", "Ink.", "Status.", "ScoreArc", ".tint(", "Surface."):
        assert word not in accessory, word
    # The one-line face is one Text and nothing else.
    inline = accessory[accessory.index("case .inline:"):]
    inline = inline[:inline.index("}")]
    assert [ln.strip() for ln in inline.splitlines() if ln.strip()] == [
        "case .inline:", "Text(WidgetAccessory.inline(shownState, shownExpiry, locale: locale))"]
    # The texts hold no em dash, and the one-line face's two scores are separated by a middle dot.
    core = (HERE / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "WidgetAccessory.swift").read_text()
    assert "\u2014" not in core and "\\u{2014}" not in core
    assert 'public static let separator = " \\u{00B7} "' in core


def _code(path):
    """A Swift file without its // comments."""
    return "\n".join(line.split("//", 1)[0] for line in path.read_text().splitlines())


def _body(code, head):
    """The braced body that follows `head` in `code`, braces included."""
    at = code.index(head)
    start = code.index("{", at + len(head) - 1)
    depth = 0
    for i in range(start, len(code)):
        depth += {"{": 1, "}": -1}.get(code[i], 0)
        if depth == 0:
            return code[start:i + 1]
    raise AssertionError(head)


def test_the_widget_reads_only_the_apps_entry_and_draws_the_rules():
    # The widget reads the app's keychain entry (widget.json) and nothing else; every state, entry date and text
    # comes from RingDiaryCore. The gallery preview never reads the entry, and the placeholder has no numbers.
    # A read the keychain refuses while the phone is locked gives the placeholder and a retry in 15 minutes;
    # every other failure gives no snapshot, so the widget asks to open the app.
    provider = _code(WIDGET_DIR / "ScoresProvider.swift")
    read = _body(provider, "static func readSnapshot() -> (snapshot: WidgetSnapshot?, locked: Bool)")
    for line in ("let read = WidgetKeychain.read()", "switch WidgetShare.readOutcome(status: read.status) {",
                 "case .locked: return (nil, true)", "case .absent: return (nil, false)",
                 "case .found: return (read.data.flatMap { try? WidgetSnapshot.decode($0) }, false)"):
        assert line in read, line
    assert provider.count("readSnapshot()") == 3   # the snapshot, the timeline and the function itself
    placeholder = _body(provider, "func placeholder(in context: Context)")
    assert "ScoresEntry(date: Date(), state: nil, expiry: nil)" in placeholder
    snapshot = _body(provider, "func getSnapshot(in context: Context")
    preview = snapshot[snapshot.index("if context.isPreview {"):snapshot.index("} else {")]
    assert "WidgetDisplay.previewMoment(now: now, calendar: .current)" in preview and "readSnapshot" not in preview
    assert "completion(read.locked || WidgetMoment.placeholder(for: read.snapshot) ? placeholder(in: context)" in snapshot
    timeline = _body(provider, "func getTimeline(in context: Context")
    # Locked, or Privacy mode on in the app (P2): the placeholder; a new try in 15 minutes only when locked.
    locked = _body(timeline, "guard !read.locked, !WidgetMoment.placeholder(for: read.snapshot) else")
    assert "completion(Timeline(entries: [placeholder(in: context)]," in locked
    assert "policy: read.locked ? .after(now.addingTimeInterval(WidgetShare.lockedRetry)) : .never))" in locked
    assert "return" in locked
    assert "WidgetDisplay.moments(read.snapshot, now: now, calendar: .current)" in timeline
    assert "policy: .atEnd" in timeline
    root = _code(WIDGET_DIR / "WidgetRoot.swift")
    assert root.count(".widgetURL(") == 1   # Apple: more than one is undefined
    assert ".widgetURL(WidgetShare.openURL(day: WidgetDisplay.tapDay(entry.state)))" in root
    assert ".containerBackground(Surface.card, for: .widget)" in root
    # Texts come from WidgetWording: the only literals are SF Symbol names (the moved tokens in Palette.swift keep
    # the sleep stages' names, as before).
    for path in [p for p in _widget_swift() if p.name != "Palette.swift"]:
        literals = re.findall(r'"[^"]*"', _code(path))
        assert set(literals) <= {'"exclamationmark.circle.fill"'}, (path.name, literals)
    # The faces draw the rings through ScoreArc with no animation and no state; ScoreRing keeps its own.
    faces = _code(SHARED_DIR / "WidgetFaces.swift")
    for word in ("withAnimation", "@State", ".animation(", "onAppear"):
        assert word not in faces and word not in _code(SHARED_DIR / "ScoreArc.swift"), word
    assert "ScoreArc(" in faces and "Circle()" not in faces
    ring = _body(_code(APP / "DesignSystem.swift"), "struct ScoreRing: View")
    assert "ScoreArc(fraction: score == nil ? nil : (shown ? fraction : 0), color: color, lineWidth: line," in ring
    assert "withAnimation(.spring(duration: 0.8)) { shown = true }" in ring and "Circle()" not in ring


def test_shared_folder_is_in_both_targets():
    # One folder of SwiftUI files (the tokens, the score arc and the widget's faces) compiled into both targets,
    # while the widget still links only RingDiaryCore (test_widget_links_only_ringdiarycore).
    text = PBXPROJ.read_text()
    shared = _objects(text, "PBXFileSystemSynchronizedRootGroup")["7A0000000000000000000020"]
    assert "path = Shared;" in shared and "exceptions" not in shared
    for name in ("RingDiary", "RingWidget"):
        groups = re.search(r"fileSystemSynchronizedGroups = \((.*?)\);", _target(text, name), re.S).group(1)
        assert "7A0000000000000000000020 /* Shared */," in groups, name
    main = _objects(text, "PBXGroup")["7A0000000000000000000002"]
    assert re.findall(r"/\* (\w+) \*/,", main) == ["RingDiary", "RingWidget", "Shared", "Config", "Products"]
    # The tokens moved out of the app's folder: one definition of each, in Shared.
    for name in ("enum Metric", "enum Surface", "enum Ink", "enum DashFont", "enum Space", "enum Radius",
                 "func inProgressOpacity", "struct ScoreArc", "struct WidgetFace", "enum FaceSize"):
        holders = [p.name for p in [*sorted(APP.glob("*.swift")), *sorted(SHARED_DIR.glob("*.swift")),
                                    *sorted(WIDGET_DIR.glob("*.swift"))] if re.search(r"\b%s\b" % name, _code(p))]
        assert len(holders) == 1 and (SHARED_DIR / holders[0]).is_file(), (name, holders)


def test_the_app_publishes_the_widget_after_each_read():
    model = _code(APP / "RingSyncModel.swift")
    refresh = _body(model, "func refreshPhoneSummary() async")
    lines = [ln.strip() for ln in refresh.strip("{}").strip().splitlines() if ln.strip()]
    assert lines[-3:] == ["lastPhoneSnapshot = snap", "phoneDataVersion += 1", "publishWidget()"]
    publish = _body(model, "private func publishWidget()")
    assert [ln.strip() for ln in publish.splitlines() if ln.strip()][1] == "guard !isDemo else { return }"
    assert "WidgetPublisher.publish(WidgetSnapshot.make(" in publish
    assert "read: snap != nil" in publish and "previous: WidgetPublisher.current()" in publish
    for head in ("func setWakeMinute(_ minute: Int)", "private func keep(_ candidate: RingCandidate)"):
        body = _body(model, head)
        assert [ln.strip() for ln in body.splitlines() if ln.strip()][-2] == "publishWidget()", head
    # Only these three, the Privacy mode switch (P2) and its retry at the next foreground call it, and only it and
    # the Simulator's debug file publish.
    assert model.count("publishWidget()") == 6
    assert "WidgetPublisher.update(foreground: foreground, hidden: hidden, clockReload: change.reload) { publishWidget() }" in model
    assert "func privacyModeChanged() { publishWidget() }" in model
    publisher = _code(APP / "WidgetPublisher.swift")
    # The entry is updated in place and added only when there is none; its protection (readable after the first
    # unlock, this phone only) is set once, in the add, never in a query or an update.
    store = _body(publisher, "private static func store(_ data: Data) -> Bool")
    assert "SecItemUpdate(entry as CFDictionary, [kSecValueData: data] as CFDictionary)" in store
    assert "guard status == errSecItemNotFound else { return status == errSecSuccess }" in store
    assert "add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly" in store
    assert store.index("SecItemUpdate(") < store.index("errSecItemNotFound") < store.index("SecItemAdd(")
    assert len(re.findall(r"\bkSecAttrAccessible\b", publisher)) == 1
    assert len(re.findall(r"\bkSecAttrAccessibleAfterFirstUnlockThisDeviceOnly\b", publisher)) == 1
    # current() trusts the entry only after this install wrote it, and publish notes that before the reload.
    current = _body(publisher, "static func current() -> WidgetSnapshot?")
    assert "guard UserDefaults.standard.bool(forKey: WidgetShare.writtenKey)," in current
    publish = _body(publisher, "static func publish(_ snapshot: WidgetSnapshot)")
    # The rule (only a changed entry is written; a refused Privacy mode write removes the old one) is
    # WidgetWrite.publish in RingDiaryCore, tested there.
    assert "WidgetWrite.publish(snapshot, previous: current(), write: { store($0) }" in publish
    assert (publish.index("UserDefaults.standard.set(true, forKey: WidgetShare.writtenKey)")
            < publish.index("WidgetCenter.shared.reloadTimelines(ofKind: WidgetShare.widgetKind)"))
    assert "@MainActor\nenum WidgetPublisher {" in publisher
    # The store hands over the nights Readiness's baseline has today; it reads nothing new.
    store = _code(APP / "PhoneRingStore.swift")
    assert "todayReadinessNights: todayReport?.scores.readiness.nights," in store


def test_the_summary_after_a_sync_holds_background_time():
    model = _code(APP / "RingSyncModel.swift")
    finish = _body(model, "private func finish(_ result: SyncResult?")
    lines = [ln.strip() for ln in finish.strip("{}").splitlines() if ln.strip()]
    # One grace, begun first, before the sync's own background time can end.
    assert lines[0] == 'let grace = BackgroundGrace.begin("Ring summary")'
    assert finish.count("BackgroundGrace.begin(") == 1 and model.count("BackgroundGrace.begin(") == 1
    assert finish.index("BackgroundGrace.begin(") < finish.index("defer { endBackgroundTask() }")
    # The early return ends it.
    early = finish[finish.index("guard let result else {"):]
    assert [ln.strip() for ln in early.splitlines()[:3]] == ["guard let result else {", "grace.end()", "return"]
    # The summary read (and so the widget's entry), Apple Health's trigger, the pairing line, the plan and the day's
    # backup (which has a grace of its own), then the end of the grace, last.
    task = _body(finish, "Task {")
    steps = [ln.strip() for ln in task.strip("{}").splitlines() if ln.strip()]
    assert steps == ["await refreshPhoneSummary()", "HealthExportModel.shared.trigger(.syncEnded)", "refreshPairing()",
                     "planAutomaticSync()", "if !stepsOnly { backUpByItself(synced: outcome != .failed) }", "grace.end()"]
    assert finish.count("grace.end()") == 2
    # Then, holding no background time, the pairing line once more when the link can tell: it answers only
    # once its systemHoldDelay has passed since the app let the ring go, which a sync that reached the ring
    # no longer waits out before it returns.
    later = _body(finish[finish.index(task) + len(task):], "Task {")
    assert [ln.strip() for ln in later.strip("{}").splitlines() if ln.strip()] == [
        "guard let wait = link?.systemHoldDelay else { return }", "try? await Task.sleep(for: wait + .seconds(1))",
        "refreshPairing()"]
    assert finish.count("Task {") == 2
    # The sync's own background task is handled as before.
    assert model.count("backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: \"Ring sync\")") == 1
    grace = _code(APP / "BackgroundGrace.swift")
    assert "@MainActor\nfinal class BackgroundGrace {" in grace
    handler = grace[grace.index("beginBackgroundTask(withName: name)"):]
    handler = handler[:handler.index("return grace")]
    assert "MainActor.assumeIsolated { grace.end() }" in handler and "cancel" not in handler
    assert grace.count("endBackgroundTask(") == 1 and "guard id != .invalid else { return }" in grace


def test_the_store_empties_the_wal_file_after_each_write_and_reads_only_a_held_snapshot_during_a_sync():
    # The phone's file is in WAL mode, with a read-only reader that holds one read from the start of each sync
    # to its end. SQLite's own checkpoints cannot pass a held read, so the store empties the -wal file itself
    # once no read is held: after each sync and after an import of the Mac's history, the only two writes.
    store = _code(APP / "PhoneRingStore.swift")
    sync = _body(store, "func sync(link: any RingLink")
    assert "readerHeld = (try? reader.database.connection.beginReadSnapshot()) != nil" in sync
    ended = sync.index("reader?.database.connection.endReadSnapshot()")
    assert ended < sync.index(
        "if let reader, !reader.database.connection.inTransaction { try? history.database.checkpointWAL() }")
    imported = _body(store, "func importBackup(atPath path: String, now: Date)")
    assert "if reader?.database.connection.inTransaction != true { try? history.database.checkpointWAL() }" in imported
    assert imported.index("checkpointWAL()") < imported.index("dataChanged()") < imported.index("importMacBackup(")
    restored = _body(store, "func importPhoneBackup(atPath path: String, keys: [Data], sealer: BackupSealer,")
    assert "if reader?.database.connection.inTransaction != true { try? history.database.checkpointWAL() }" in restored
    assert restored.index("checkpointWAL()") < restored.index("dataChanged()") < restored.index("importPhoneBackup(")
    assert store.count("checkpointWAL()") == 3
    # During a sync the five reads use the reader only while its read is still open (SQLite ends it itself
    # after an I/O or memory error); otherwise they refuse, as without WAL.
    reads = _body(store, "private func readHistory() throws -> RingHistory")
    lines = [ln.strip() for ln in reads.strip("{}").splitlines() if ln.strip()]
    assert lines == ["guard syncing else { return history }", "guard readerHeld, let reader else { throw StoreError.busy }",
                     "guard reader.database.connection.inTransaction else {", "readerHeld = false",
                     "throw StoreError.busy", "}", "return reader"]
    for name in ("func night(now: Date)", "func snapshot(now: Date", "func dashboardIndex(", "func dayPage(", "func newestBattery("):
        assert "let store = try readHistory()" in _body(store, name), name
    assert store.count("try readHistory()") == 5

def test_the_debug_widget_file_and_gallery_are_simulator_only():
    model = _code(APP / "RingSyncModel.swift")
    outside = model.replace(_body(model, "private func publishWidget()"), "")
    assert outside.count("WidgetPublisher.publish(") == 1
    raw = (APP / "RingSyncModel.swift").read_text()
    debug = raw[raw.index("#if DEBUG && targetEnvironment(simulator)\n    /// Made-up values"):]
    debug = debug[:debug.index("#endif")]
    assert 'if screen == "widget-file" {' in debug
    assert "WidgetPublisher.publish(WidgetSnapshot.example(now: Date(), calendar: calendar))" in debug
    for path in sorted(APP.glob("*.swift")):
        if path.name == "DeleteAllRun.swift":   # Delete all my data only removes the entry
            assert _code(path).count("WidgetPublisher") == _code(path).count("WidgetPublisher.removeForDeletion()") == 1
        elif path.name not in ("RingSyncModel.swift", "WidgetPublisher.swift"):
            assert "WidgetPublisher" not in _code(path), path.name
    gallery = (APP / "WidgetGallery.swift").read_text()
    code = gallery[gallery.index("#if DEBUG && targetEnvironment(simulator)\n"):]
    assert code.rstrip().endswith("#endif") and code.count("#endif") == 1
    assert "struct WidgetGallery" not in gallery[:gallery.index("#if DEBUG")]
    root = (APP / "RingDiaryApp.swift").read_text()
    assert ("#if DEBUG && targetEnvironment(simulator)\n"
            "        // Sample mode only: RING_DIARY_DEMO_SCREEN=widget (and its pages) draws the widget's faces over it.\n"
            "        .overlay { WidgetGalleryScreen() }\n#endif\n") in root
    assert "WidgetGallery" not in _code(APP / "TodayView.swift")


def test_a_widget_tap_opens_today_on_its_day():
    tabs = _code(APP / "TodayView.swift")
    main = tabs[tabs.index("struct MainTabs: View {"):tabs.index("final class ScrubClock")]
    assert (".onOpenURL { url in\n"
            "            guard WidgetShare.opensToday(url) else { return }\n"
            "            showExperiments = false\n"
            "            tab = .today\n"
            "            dash.open(day: WidgetShare.requestedDay(url), store: ring.dashboardStore)\n"
            "        }\n") in main
    dash = _code(APP / "DashboardModel.swift")
    # The tap's day is kept for the read that follows it (WidgetDayRequest, tested on Linux), and a day the
    # person picks drops it: every choice from the screens goes through choose, the reads through show.
    assert ("let day = request.reread(selected: selected, shownToday: index?.today, freshToday: fresh.today,\n"
            "                                         in: fresh.days)\n"
            "                index = fresh\n"
            "                indexData = asked\n"
            "                show(day, store: store, force: true)\n") in dash
    assert "show(request.tapped(day, today: index?.today, in: days), store: store)" in dash
    assert ("    func choose(_ day: String?, store: PhoneRingStore?) {\n"
            "        request.picked()\n"
            "        show(day, store: store)\n"
            "    }\n") in dash
    assert "    private func show(_ day: String?, store: PhoneRingStore?, force: Bool = false) {\n" in dash
    assert "pendingDay" not in dash
    assert dash.count("show(") == 4 and dash.count("request.") == 3
    # No URL type is registered: the widget's tap opens the app, and the app reads its own link (design, risk 5).
    assert "CFBundleURLTypes" not in INFO.read_text()


def test_the_widget_shares_one_keychain_entry_and_names_no_group():
    # The app's entry lands in its own default keychain group, and the widget, which joins that group, searches
    # every group it has, so no code names a group. No App Group is left in the code or the entitlements.
    core = WIDGET_CORE.read_text()
    assert 'public static let keychainService = "ringdiary.widget"' in core
    assert "public static let keychainAccount = fileName" in core
    assert 'public static let writtenKey = "widgetEntryWritten"' in core
    swift = [p for p in sorted((HERE / "ios").rglob("*.swift")) if ".build" not in p.parts]
    assert len(swift) > 50
    for path in swift:
        code = path.read_text()
        for word in ("kSecAttrAccessGroup", "forSecurityApplicationGroupIdentifier", "appGroupID", '"group."'):
            assert word not in code, f"{path.name}: {word}"
    for path in sorted((HERE / "ios").rglob("*.entitlements")):
        assert "application-groups" not in path.read_text(), path.name


def test_the_keychain_entry_is_written_by_the_app_only_and_never_deleted():
    # Only the app writes the widget's entry, and only in WidgetPublisher; only WidgetKeychain reads it. Only two
    # paths delete it: a Privacy mode entry the keychain refused (P2, WidgetWrite), so the old scores never stay,
    # and Delete all my data.
    # Nothing puts it in iCloud Keychain, and no query carries its protection. The one other keychain
    # user is BackupKeychain (#128): the backup keys, the only items marked for iCloud Keychain (Roshan's choice,
    # 2026-12-07), added and read there, never updated or deleted.
    swift = {p.relative_to(HERE / "ios" / "RingDiary").as_posix(): _code(p)
             for p in sorted((HERE / "ios" / "RingDiary").rglob("*.swift"))}
    assert "Shared/WidgetKeychain.swift" in swift and "RingDiary/WidgetPublisher.swift" in swift
    for name, code in swift.items():
        if name == "RingDiary/WidgetPublisher.swift":
            assert code.count("SecItemDelete") == 1
            remove = _body(code, "private static func removeEntry() -> Bool")
            assert "SecItemDelete(WidgetKeychain.query as CFDictionary)" in remove
            assert code.count("removeEntry()") == 3   # its definition, the Privacy mode use and the deletion
            assert "removeEntry()" in _body(code, "static func removeForDeletion() -> Bool")
        else:
            assert "SecItemDelete" not in code, name
        assert ("kSecAttrSynchronizable" not in code) == (name != "RingDiary/BackupKeychain.swift"), name
        assert "forSecurityApplicationGroupIdentifier" not in code and "kSecAttrAccessGroup" not in code, name
    def holders(word):
        return sorted(name for name, code in swift.items() if word in code)
    assert holders("SecItemAdd") == ["RingDiary/BackupKeychain.swift", "RingDiary/WidgetPublisher.swift"]
    assert holders("SecItemUpdate") == ["RingDiary/WidgetPublisher.swift"]
    assert holders("SecItemCopyMatching") == ["RingDiary/BackupKeychain.swift", "Shared/WidgetKeychain.swift"]
    assert holders("kSecAttrAccessible") == ["RingDiary/BackupKeychain.swift", "RingDiary/WidgetPublisher.swift"]
    assert holders("import Security") == ["RingDiary/BackupKeychain.swift", "RingDiary/WidgetPublisher.swift",
                                          "Shared/WidgetKeychain.swift"]
    backup = swift["RingDiary/BackupKeychain.swift"]
    assert 'service = "roshi-ring.backup-key"' in backup and "kSecAttrSynchronizable as String: true" in backup
    assert "kSecAttrAccessibleAfterFirstUnlock" in backup and "ThisDeviceOnly" not in backup
    for path in (HERE / "ios" / "RingKit", HERE / "ios" / "RingDiaryCore"):
        for p in path.rglob("*.swift"):
            if p.relative_to(path).parts[0] != ".build":  # what `swift test` writes there isn't ours
                assert not re.search(r"\bSecItem\w*\(", _code(p)), p.name
    keychain = swift["Shared/WidgetKeychain.swift"]
    query = _body(keychain, "static var query: [CFString: Any]")
    assert ("[kSecClass: kSecClassGenericPassword, kSecAttrService: service,\n"
            "         kSecAttrAccount: WidgetShare.keychainAccount]") in query
    read = _body(keychain, "static func read() -> (status: OSStatus, data: Data?)")
    assert "SecItemCopyMatching(match as CFDictionary, &found)" in read
    assert "return (status, status == errSecSuccess ? found as? Data : nil)" in read
    # The entitlements: the widget joins the app's own group, and nothing names an App Group.
    for path in sorted((HERE / "ios").rglob("*.entitlements")):
        assert "application-groups" not in path.read_text(), path.name


def test_the_widget_reloads_once_after_a_launch():
    # The first unlock and a clock change share a request. A failed hide must be retried before
    # any request, even on a background launch. PromiseDisplayTests exercises both event orders.
    publisher = _code(APP / "WidgetPublisher.swift")
    assert "private static var refresh = WidgetRefresh()" in publisher
    update = _body(publisher, "static func update(foreground: Bool")
    lines = [ln.strip() for ln in update.strip("{}").splitlines() if ln.strip()]
    assert lines == [
        "let action = refresh.update(foreground: foreground, hidden: hidden, clockReload: clockReload)",
        "if action.publish { publish() }",
        "if action.reload { WidgetCenter.shared.reloadTimelines(ofKind: WidgetShare.widgetKind) }",
    ]
    model = _code(APP / "RingSyncModel.swift")
    active = _body(model, "func appBecameActive()")
    assert model.count("refreshWidgetClock(foreground: true)") == 1
    assert active.index("start()") < active.index("refreshWidgetClock(foreground: true)") < active.index("Task {")
    assert "private var widgetClock = WidgetClock(ClockText.style)" in model
    follow = _body(model, "func refreshWidgetClock(foreground: Bool)")
    assert (follow.index("guard !DeleteAllRun.shared.blocksWork, !isDemo else { return }")
            < follow.index("let hidden = Self.widgetHidesReadings")
            < follow.index("let change = widgetClock.now(ClockText.style, hidden: hidden)")
            < follow.index("WidgetPublisher.update(foreground: foreground, hidden: hidden, clockReload: change.reload) { publishWidget() }")
            < follow.index("if change.changed { objectWillChange.send() }"))
    assert model.count("WidgetPublisher.update(") == 1
    publish = _body(publisher, "static func publish(_ snapshot: WidgetSnapshot)")
    assert (publish.index("UserDefaults.standard.set(false, forKey: WidgetShare.writtenKey)")
            < publish.index("if refresh.published(outcome, hidden: snapshot.readingsHidden == true) {")
            < publish.index("WidgetCenter.shared.reloadTimelines(ofKind: WidgetShare.widgetKind)"))
    # Only update, publish and Delete all my data can request a timeline.
    assert publisher.count("reloadTimelines(") == 3
    # A deletion that couldn't remove the entry must not have the widget draw it anew.
    gone = [ln.strip() for ln in _body(publisher, "static func removeForDeletion()").strip("{}").splitlines() if ln.strip()]
    assert gone == ["guard removeEntry() else { return false }",
                    "WidgetCenter.shared.reloadTimelines(ofKind: WidgetShare.widgetKind)", "return true"]


def test_the_widgets_lines_fit_it_at_the_largest_text_sizes():
    # A widget can't scroll. Lines that keep their height at the phone's own text size, with nothing else to choose
    # from, run over its edges, so each smaller choice follows in turn and the last leaves out the symbol.
    faces = _code(SHARED_DIR / "WidgetFaces.swift")
    message = _body(faces, "private func message(_ state: WidgetState) -> some View")
    choices = [ln.strip() for ln in message[message.index("ViewThatFits(in: .vertical) {"):].splitlines()[1:]]
    assert choices[:4] == ["messageLines(state)", "messageLines(state).dynamicTypeSize(.xxxLarge)",
                           "messageLines(state).dynamicTypeSize(.large)",
                           "messageLines(state, symbol: false).dynamicTypeSize(.large)"]
    scores = _body(faces, "private func scores(_ s: WidgetScores?) -> some View")
    choices = [ln.strip() for ln in scores[scores.index("ViewThatFits(in: .vertical) {"):].splitlines()[1:]]
    assert choices[:5] == ["scoreLines(s)", "scoreLines(s).dynamicTypeSize(.accessibility1)",
                           "scoreLines(s).dynamicTypeSize(.xxxLarge)", "scoreLines(s).dynamicTypeSize(.large)",
                           "scoreLines(s, wholeFooter: false).dynamicTypeSize(.large)"]
    # Its height counts whole: a footer cut short would seem to fit.
    assert ".fixedSize(horizontal: false, vertical: wholeFooter)" in _body(faces, "private func scoreLines(")
    # The small size's names shrink before they are cut, and at the Accessibility sizes, where rings would still fit but
    # their names would not, it takes the rows of text, which stop growing while both words and numbers have room.
    assert "scoreLines(s).dynamicTypeSize(...DynamicTypeSize.accessibility1)" in scores
    row = _body(faces, "private func textRow(_ name: String, _ score: Int?) -> some View")
    assert ".minimumScaleFactor(size == .small ? 0.4 : 0.7)" in row
    assert re.search(r"if size == \.small, textSize\.isAccessibilitySize \{\s+textRows\(s\)", faces)


def test_the_faces_hide_the_scores_when_ios_hides_the_widget():
    # If a locked phone shows a hidden copy of the last face instead of the placeholder, the rings draw only their
    # tracks and no number, the band words and the medium footer are left out, the score views are marked privacy
    # sensitive, and VoiceOver reads the placeholder's words instead of the scores.
    faces = _code(SHARED_DIR / "WidgetFaces.swift")
    assert "@Environment(\\.redactionReasons) private var redactionReasons" in faces
    assert "private var scoresHidden: Bool { !redactionReasons.isEmpty }" in faces
    ring = _body(faces, "private func ring(_ score: Int?, color: Color, diameter: CGFloat) -> some View")
    assert "let shown = scoresHidden ? nil : score" in ring
    assert "ScoreArc(fraction: WidgetDisplay.fraction(shown).map { CGFloat($0) }," in ring
    number = ring[ring.index("if !scoresHidden {"):]
    assert "Text(WidgetWording.number(score))" in _body(number, "if !scoresHidden")
    assert ring.rstrip("}").rstrip().endswith(".privacySensitive()")
    # The arc's fraction and the number are drawn nowhere else (ring + large-text textRow).
    assert faces.count("WidgetDisplay.fraction(") == 1 and faces.count("WidgetWording.number(") == 2
    row = _body(faces, "private func textRow(_ name: String, _ score: Int?) -> some View")
    assert "let shown = scoresHidden ? nil : score" in row
    assert "Text(WidgetWording.number(shown))" in row
    assert ".layoutPriority(1)" in row and ".privacySensitive()" in row
    columns = _body(faces, "private func mediumColumns(")
    assert columns.count("band: bands && s != nil && !scoresHidden,") == 2
    # The spoken label sits on the whole face, outside the privacy sensitive views, so it hides the scores itself.
    spoken = _body(faces, "private var spoken: String")
    assert spoken.split("\n")[1].strip() == (
        "guard let state, !scoresHidden else { return WidgetWording.spokenPlaceholder }")
    assert faces.count("WidgetWording.spoken(") == 1 and faces.count(".accessibilityLabel(") == 1
    assert ".accessibilityLabel(spoken)" in faces
    # The scores' footer ("No sleep recorded", the calibration nights) is drawn only when the scores are shown.
    # (A message's footer is only the app's expiry line.)
    assert faces.count("WidgetWording.footer(") == 2 and faces.count("WidgetWording.footer(.scores(") == 1
    at = faces.index("WidgetWording.footer(.scores(")
    assert re.sub(r"\s+", " ", faces[at - 60:at]).endswith("if let s, !scoresHidden, let footer = ")


def test_screenshot_build_signs_without_entitlements():
    # The Simulator build is made unsigned, then signed ad hoc without the entitlements file: the Simulator
    # would not launch the app when its ad hoc signature carried the HealthKit entitlement.
    text = SCREENSHOTS.read_text()
    lines = text.splitlines()
    signs = [ln for ln in lines if ln.lstrip().startswith("codesign")]
    # The embedded widget first, then the app that holds it.
    assert signs == ['codesign --force --sign - "$APP/PlugIns/RingWidget.appex"', 'codesign --force --sign - "$APP"']
    assert "entitlements" not in text.lower()
    build = next(i for i, ln in enumerate(lines) if "CODE_SIGNING_ALLOWED=NO" in ln)
    # The widget's gallery pages: every page of WidgetSamples (3 small, 4 medium, 4 Lock Screen, pinned by its
    # Linux test).
    pages = re.search(r"for page in (widget [\w \\\n-]+); do", text).group(1).replace("\\", " ").split()
    assert pages == ["widget", "widget-2", "widget-3", "widget-medium", "widget-medium-2", "widget-medium-3",
                     "widget-medium-4", "widget-lock", "widget-lock-2", "widget-lock-3", "widget-lock-4"]
    tests = (HERE / "ios" / "RingDiaryCore" / "Tests" / "RingDiaryCoreTests" / "WidgetFaceRulesTests.swift").read_text()
    assert "XCTAssertEqual(WidgetSamples.pages(.small).count, 3)" in tests
    assert "XCTAssertEqual(WidgetSamples.pages(.medium).count, 4)" in tests
    assert "XCTAssertEqual(WidgetSamples.pages(.lockScreen).count, 4)" in tests
    assert re.search(r"for size in large accessibility-extra-large; do", text)
    install = next(i for i, ln in enumerate(lines) if ln.startswith('xcrun simctl install "$UDID" "$APP"'))
    assert build < lines.index(signs[0]) < lines.index(signs[1]) < install


def test_the_app_never_asks_for_pairing_or_reads_raw_bluetooth():
    # The app reaches the ring only through RingSync's CoreBluetoothLink and SyncEngine; the widget never does.
    for path in [*sorted(APP.glob("*.swift")), *_widget_swift()]:
        code = "\n".join(line.split("//", 1)[0] for line in path.read_text().splitlines())
        assert "import CoreBluetooth" not in code, path.name
        assert "CBCentralManager" not in code and "writeValue(" not in code, path.name
        assert "PacketGuard" not in code, path.name   # the engine is the only caller


def test_no_device_identifiers_or_medical_words_in_the_app():
    mac = re.compile(r"\b[0-9A-Fa-f]{2}([:-])(?:[0-9A-Fa-f]{2}\1){4}[0-9A-Fa-f]{2}\b")
    uuid = re.compile(r"\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\b")
    words = re.compile(r"(?i)\b(diagnos\w*|disease\w*|illness\w*|treat|treatment|symptom\w*|medical advice)\b")
    for path in [INFO, WIDGET_PLIST, ENTITLEMENTS, WIDGET_ENTITLEMENTS, *sorted(APP.glob("*.swift")), *_widget_swift(),
                 *sorted((HERE / "ios" / "RingDiaryCore" / "Sources").rglob("*.swift"))]:
        text = path.read_text()
        assert not mac.search(text), f"{path.name}: looks like a device address"
        assert not uuid.search(text), f"{path.name}: looks like a device identifier"
        assert not re.search(r"R09_[0-9A-Fa-f]{4}", text), f"{path.name}: looks like a ring name"
        assert "/Users/" not in text, path.name
        assert not re.search(r"[\w.+-]+@[\w-]+\.[A-Za-z]{2,}", text), f"{path.name}: looks like an email address"
        for line in text.splitlines():
            if '"' in line:
                assert not words.search(line), f"{path.name}: {line.strip()}"


def test_no_app_text_reads_like_a_medical_device():
    # General wellness only (FDA's General Wellness guidance, 6 Jan 2026; App Store 1.4.1): no text the app
    # shows names a condition, calls a reading abnormal, claims clinical accuracy, says the ring measures
    # body temperature, or says the app detects or warns about anything about your health.
    quoted = re.compile(r'"((?:[^"\\\n]|\\.)*)"')
    words = re.compile(
        r"(?i)\b(infect\w*|fever\w*|covid\w*|flu|influenza|apno?ea|insomnia|arrhythm\w*|afib|atrial|"
        r"hypertens\w*|hypotens\w*|diabet\w*|hypox\w*|tachycard\w*|bradycard\w*|abnormal\w*|pathologic\w*|"
        r"patient\w*|clinically|clinical[- ]grade|medical[- ]grade|body temperature|pulse oximet\w*|"
        r"see a doctor|get checked|detects?|warns? you)\b")
    found = 0
    for path in [*sorted(APP.glob("*.swift")), *_widget_swift(),
                 *sorted((HERE / "ios" / "RingDiaryCore" / "Sources").rglob("*.swift"))]:
        for number, line in enumerate(path.read_text().splitlines(), 1):
            if line.lstrip().startswith("//"):
                continue
            for text in quoted.findall(line):
                found += 1
                for sentence in re.split(r"(?<=\.) ", text):
                    # Saying what a reading is not is allowed: "not body temperature", "not a pulse oximeter".
                    if re.search(r"(?i)\bnot (your )?(body temperature|a pulse oximeter)", sentence):
                        continue
                    assert not words.search(sentence), f"{path.name}:{number}: {sentence}"
    assert found > 100   # the scan sees the app's texts
    # Every tab that shows scores or night readings ends with the wellness line.
    for name in ("TodayView.swift", "TrendsScreen.swift"):
        assert "Text(Wording.notMedical)" in (APP / name).read_text(), name
    # The Settings page's About card shows SettingsLayout.about, whose last paragraph is the wellness line.
    assert "ForEach(SettingsLayout.about" in (APP / "SettingsPage.swift").read_text()
    layout = (APP.parents[1] / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "SettingsLayout.swift").read_text()
    assert layout.rstrip().endswith("Wording.notMedical,\n    ]\n}")


def test_no_app_text_says_find_my():
    # The ring chooser is "Choose my ring" and the screen about where the ring is, "Ring nearby": no text the
    # app shows says "Find my", which is Apple's Find My (the Ring nearby design, 5.1 and 5.8).
    quoted = re.compile(r'"((?:[^"\\\n]|\\.)*)"')
    found = 0
    for path in [*sorted(APP.glob("*.swift")), *sorted((HERE / "ios" / "RingDiaryCore" / "Sources").rglob("*.swift"))]:
        for number, line in enumerate(path.read_text().splitlines(), 1):
            for text in quoted.findall(line):
                found += 1
                assert "find my" not in text.lower(), f"{path.name}:{number}: {text}"
    assert found > 100   # the scan sees the app's texts
    settings = (APP / "RingSettingsSection.swift").read_text()
    assert '"Choose my ring" : "Choose my ring again"' in settings
    assert 'Text("Looking for rings…")' in settings and "Looking for rings nearby" not in settings


_TEXT_OPENS = re.compile(r'(#*)"')


def _swift_line(line):
    """One line of Swift, read from left to right: (the line without its // comment, the texts on it).

    A text is one "..." of the code with all it holds, a value put into it included: "\\(a ?? "0h 00m") left" is one
    text. Two slashes inside a text belong to it ("https://..."), so no comment starts there. A raw text (#"..."#)
    is as a rule a pattern the code matches with, not a text the app shows: it is read past and is not among the
    texts. A comment between /* and */ is read past too, and so are the three quotes that open or close a text of
    several lines: the lines between them are read as code."""
    texts, opened, i = [], [], 0   # opened: the texts not closed yet, innermost last: [its #s, brackets open, start]
    while i < len(line):
        inner = opened[-1] if opened else None
        if inner and inner[1] == 0:                               # inside a text
            if line.startswith("\\" + inner[0], i):               # an escaped character, or "\(": a value starts
                i += len(inner[0]) + 1
                inner[1] = 1 if line.startswith("(", i) else 0
                i += 1
            elif line.startswith('"' + inner[0], i):              # the text ends
                opened.pop()
                if not opened and not inner[0]:
                    texts.append(line[inner[2]:i])
                i += len(inner[0]) + 1
            else:
                i += 1
            continue
        # Code: outside every text, or inside a value put into one.
        if not opened and line.startswith("//", i):
            return line[:i], texts
        if not opened and line.startswith("/*", i):
            i = line.find("*/", i + 2) + 2 if "*/" in line[i + 2:] else len(line)
            continue
        start = _TEXT_OPENS.match(line, i)
        if not start:
            if inner:
                inner[1] += {"(": 1, ")": -1}.get(line[i], 0)
            i += 1
        elif line.startswith('"""', start.end() - 1) and not (start[1] and '"' + start[1] in line[start.end():]):
            i = start.end() + 2                                   # a text of several lines starts or ends here
        else:
            opened.append([start[1], 0, start.end()])
            i = start.end()
    if opened and not opened[0][0]:
        texts.append(line[opened[0][2]:])                         # not closed on this line: the rest of the line
    return line, texts


def _swift_code(path):
    """A Swift file without its // comments, each line read by `_swift_line`."""
    return "\n".join(_swift_line(line)[0] for line in path.read_text(encoding="utf-8").splitlines())


def _glued_lengths(paths):
    """Every line in `paths` whose text glues a number to "h", "m" or "s" ("0m", "7h 05m", "\\(minutes)m", "90s"):
    [(where, line)], and the number of texts read.

    What it cannot see: a unit that is joined on or comes from a name ("\\(m)" + "m", "\\(m)\\(unit)"), a value before
    its unit in a raw text, and a text of several lines. The app's files have no text of several lines, and the test
    below holds them to that; RingKit's are its SQL and the instructions for the note, which no screen shows. It
    does not look at the kind of space before a unit: UnitGapTests does, on the texts themselves."""
    # Digits and the unit, looked for in the whole line that holds a text (no Swift code has such a word outside a
    # text). Before the digits stands no letter and no digit, and no digit with a "." or ":" after it: "23:30h" and
    # "1.5.7h" are no lengths, "Asleep:7h" and "night.6h" are. The same rule as `Wording.spacedDurations`. Parts
    # with nothing between them ("7h05m", "1h30m15s") are one glued length; "7h05" and "2m3" are none.
    digits = re.compile(r"(?<![A-Za-z0-9])(?<!\d[.:])\d+(?:\.\d+)?[hms](?:\d+[hms])*(?![A-Za-z0-9])")
    # A value put into the text and then the unit, unless that value is the gap itself, under one of its two names.
    # No other name is excused, whatever it ends in: "\(gap)m" may hold a number (`let gap = abs(a - b)`).
    value = re.compile(r"(?<!\\\(unitGap)(?<!\\\(Wording\.unitGap)\)[hms](?![A-Za-z0-9_])")
    found, seen = [], 0
    for path in paths:
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            code, texts = _swift_line(line)
            seen += len(texts)
            # A raw text is not among the texts, but its line is read for digits glued to a unit all the same, in
            # case one is ever shown (Text(#"Awake 0m"#)). The patterns the code matches with hold no such digits.
            if any(value.search(text) for text in texts) or ((texts or '#"' in code) and digits.search(code)):
                found.append((f"{path.name}:{number}", code.strip()))
    return found, seen


def test_no_app_text_glues_a_number_to_its_unit_of_time():
    # "Awake 0m" read as "Om": every length of time the app words itself has the gap of `Wording.unitGap` between
    # a number and its unit ("0 m", "7 h 54 m"). RingKit keeps the form it shares with the Mac ("7h 05m"), and the
    # app gives it the gap where it shows it (the next test): its glued lines are counted below.
    # Each group is every Swift file under its folders, subfolders too: Xcode builds whatever lies in them.
    groups = {"app": sorted(APP.rglob("*.swift")),
              "widget": [*sorted(WIDGET_DIR.rglob("*.swift")), *sorted(SHARED_DIR.rglob("*.swift"))],
              "core": sorted((HERE / "ios" / "RingDiaryCore" / "Sources").rglob("*.swift"))}
    assert {path.parent for path in groups["widget"]} >= {WIDGET_DIR, SHARED_DIR} and len(groups["widget"]) >= 8
    # No group is passed over: each gives at least this many texts (819, 4 and 968 when this was written).
    least = {"app": 700, "widget": 1, "core": 900}
    for name, paths in groups.items():
        found, seen = _glued_lengths(paths)
        assert (name, found) == (name, [])
        assert seen >= least[name], (name, seen)
        for path in paths:
            # The scan reads line by line, so a text of several lines would be read as code.
            assert '"""' not in path.read_text(encoding="utf-8"), f"{path.name}: a text of several lines"
    screens = [path for paths in groups.values() for path in paths]
    # The scan finds each glued shape (made-up lines, and RingKit's own formatter).
    import tempfile
    with tempfile.TemporaryDirectory() as tmp:
        sample = Path(tmp) / "Sample.swift"
        sample.write_text(
            'let a = "Awake 0m"\nlet b = "\\(m / 60)h \\(m % 60)m"\nlet c = "kept between 7h and 9h"\n'
            'let d = "\\(x)\\(unitGap)m and \\(y)\\(Wording.unitGap)h"   // "7h 05m"\n'
            'let e = "45 min, 42 ms, 3 bpm, 08:15, 6.5 thousand, %/h, 3 h+"\n'
            'let f = text.range(of: #"(\\d+)h (\\d{1,2})m"#, options: .regularExpression)\n'
            'let g = "\\(name) \\(length(minutes) ?? "0h 00m")"\n'
            'let h = "Wait 90s"\nlet i = "\\(seconds)s left"\n'
            'let j = "\\(n) night\\(n == 1 ? "" : "s"), 5 steps, \\(count)%"\n'
            'let k = "Awake under \\(minutes)m."\nlet l = "\\(hours)h(or so)"\n'
            # 13 to 15: a value before the unit that is not the gap, whatever its name ends in.
            'let m = "\\(gap)m shorter"\nlet n = "about \\(c.gap)h apart"\nlet o = "\\(m)\\(other.unitGap)m"\n'
            # 16 to 18: a length straight after a colon or a full stop; a clock time and a version are none.
            'let p = "Asleep:7h"\nlet q = "A short night.6h"\nlet r = "at 23:30h, version 1.5.7h"\n'
            # 19 to 21: two slashes inside a text start no comment; after the text they do.
            'let s = "See https://example.org/help, about 45m"\n'
            'let t = "https://example.org/help"   // about 45m, as in "7h 05m"\n'
            'let u = "say \\"//\\" \\\\" + "\\(n)h"   // "7h"\n'
            # 22 to 25: a text after a raw text, a text inside a value, a raw text that holds quotes and slashes,
            # and a text after a comment between /* and */.
            'let v = f(#"(\\d+)h"#, "\\(n)m")\nlet w = "\\(late ? "\\(n)m" : "")"\n'
            'let x = #"a "b" // c"# + "\\(n)m"   // "7h"\n'
            'let y = "ok" /* see https://example.org */ + "\\(n)m"\n'
            # 26 and 27: a raw text that holds a length in digits is found; a pattern with other digits is not.
            'let z = Text(#"Awake 0m"#)\n'
            'let aa = text.range(of: #"^\\d{4}-\\d{2}-\\d{2}$"#, options: .regularExpression)\n'
            # 28 and 29: parts with nothing between them are one glued length; a unit with digits after it is none.
            'let ab = "Awake 7h05m, done in 1h30m15s"\nlet ac = "build 2m3, at 7h05"\n', encoding="utf-8")
        hits, seen = _glued_lengths([sample])
        assert [int(where.split(":")[1]) for where, _ in hits] == [1, 2, 3, 7, 8, 9, 11, 12, 13, 14, 15, 16, 17, 19,
                                                                   21, 22, 23, 24, 25, 26, 28]
        # One text a line: none on lines 6, 26 and 27 (raw texts only), one on 7 and 23 (the text inside a value is
        # part of the outer one), two on 21 and 25.
        assert seen == 28
    # The gap's name stands for the gap and nothing else, since the scan excuses it by name: `unitGap` is declared
    # once, in Wording, and `shortDuration` takes it under the same name. A second `let unitGap = ...` fails here.
    named = [(path.name, line.strip()) for path in screens for line in _swift_code(path).splitlines()
             if re.search(r"(?<!\\\()(?<!Wording\.)\bunitGap\b", line)]
    assert named == [("Dashboard.swift", "let m = max(0, minutes), unitGap = Wording.unitGap"),
                     ("Wording.swift", 'public static let unitGap = "\\u{00A0}"')]
    # Two more ways a glued length could reach a screen, which the scan above does not read: a format string
    # ("%dh %02dm"), and RingKit's glued formatters called from the app (they word the shared texts, which get
    # their gap from `Wording.spacedDurations`; a screen's own lengths come from RingDiaryCore's formatters).
    glued_format = re.compile(r"%[-+0-9.]*l{0,2}[dfu@][hms](?![A-Za-z0-9_])")
    assert glued_format.search('String(format: "%dh %02dm", h, m)') and glued_format.search('"%.1fh"')
    assert not glued_format.search('String(format: "%02d", m % 60)') and not glued_format.search('"%d min, %d%%"')
    for path in screens:
        code = _swift_code(path)
        assert not glued_format.search(code), path.name
        assert not re.search(r"\bhm\(|\bformatLength\(", code), path.name
    # The shared wording, all of RingKit: these are its only glued lines, in the two shapes that
    # `Wording.spacedDurations` gives the gap (hours with minutes, hours alone: "7h+", and the "9h" of "7–9h"). A
    # new glued line here has to be one of the two shapes, or `spacedDurations` and its tests learn the new one first
    # (UnitGapTests runs it over the shared wording's own texts, as the golden files hold them).
    kit_files = sorted((HERE / "ios" / "RingKit" / "Sources").rglob("*.swift"))
    kit, seen = _glued_lengths(kit_files)
    assert seen > 1000   # the scan sees RingKit's texts
    assert [(where.split(":")[0], text) for where, text in kit] == [
        ("Insights.swift", '? "long night (\\(hm(asleep)) vs 7\\u{2013}9h target)"'),
        ("Insights.swift", ': "short night (\\(hm(asleep)) vs 7h+ target)"'),
        ("Scores.swift", '"\\(Py.floorDiv(minutes, 60))h \\(Py.pad2(Py.floorMod(minutes, 60)))m"'),
    ]
    assert not any("unitGap" in path.read_text(encoding="utf-8") for path in kit_files)   # RingKit has no such name


def test_worded_texts_are_shown_with_the_gap():
    # The note and the score lines arrive worded with the shared form ("7h 54m"), from RingKit or from the Mac.
    # Every place that shows one passes it through `Wording.forScreen`, which also puts its times on the phone's clock; nothing stored is changed.
    cards = (APP / "DashboardCards.swift").read_text(encoding="utf-8")
    today = (APP / "TodayView.swift").read_text(encoding="utf-8")
    data = (APP / "DashboardData.swift").read_text(encoding="utf-8")
    assert ".accessibilityLabel(Wording.forScreen(note.text))" in cards
    assert "let text = Wording.forScreen(note.text)\n        let parts = DashboardWording.firstSentence(text)" in cards
    assert "Text(Wording.forScreen(note.text))" in today      # the note on its own card
    assert "Text(Wording.forScreen(r))" in today              # the Mac summary's score cards
    assert "self.insight = Wording.spacedDurations(insight)" in data    # the phone's own score cards
    assert cards.count("Text(ClockText.inText(block.insight))") == 1
    # What a `.text` is read from, file by file. A note's text is read as `note.text` and in no other way, so the
    # rule below sees every read of one: `note?.text`, `note!.text`, `n.text` or `$0.text` fails here, and so does a
    # new owner of a `.text` until it is named here, with a look at what it holds. The other owners hold texts the
    # phone words itself: a Health line, a caption, the Activity label, a problem with an import, a view's own text.
    owner = re.compile(r"([\w$?!\\)\]]*)\.text\b(?!\()")
    assert owner.findall('Text(note?.text ?? ""); Text(note!.text); Text(n.text); notes.map { Text($0.text) }') == [
        "note?", "note!", "n", "$0"]
    assert owner.findall('Text(Wording.spacedDurations(page.note.text)); .text("a"); case .text(let s):') == ["note"]
    owners = {"DashboardCards.swift": {"note", "line", "c"}, "DesignSystem.swift": {"self"},
              # The person's own words, shown as they wrote them, and what became of a recording (no numbers).
              "DreamDiaryPage.swift": {"dream", "!dream", "notice"},
              "HealthSection.swift": {"line", "\\"}, "RingSyncModel.swift": {"note", "problem"},
              "RestoreModel.swift": {"problem"},   # why the picked file couldn't be copied
              "TodayView.swift": {"note", "activityLabel"},
              "ExperimentsPage.swift": {"line?"},   # what runs, no numbers from the nights (ExperimentsLine)
              "SetupView.swift": {"self"},
              "RecoveryCodeModel.swift": {"code"},   # the recovery code itself: letters and numbers, no reading
              "DoctorReportPage.swift": {"doc"}}   # the "doc.text" picture name, not a text
    screens = []
    for folder in (APP, WIDGET_DIR, SHARED_DIR):
        screens += sorted(folder.rglob("*.swift"))
    for path in screens:
        code = _swift_code(path)
        assert (path.name, set(owner.findall(code))) == (path.name, owners.get(path.name, set()))
        # A note's text reaches the screen only through the gap; the one other use copies a note (sample mode).
        for use in re.findall(r"[\w.(]*\(?note\.text\)?", code):
            assert "forScreen(note.text)" in use or (path.name == "RingSyncModel.swift" and use == "note.text"), \
                f"{path.name}: {use}"
        assert "Text(r)" not in code, path.name
        # A score's one-line reason is never put on screen straight from the summary or the scores.
        assert not re.search(r"Text\([^\n]*\binsights\.", code), path.name
    core = HERE / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore"
    summary = (core / "TodaySummary.swift").read_text(encoding="utf-8")
    assert "spacedDurations" not in summary   # the summary keeps the text as it came


def test_pull_down_syncs_on_every_tab():
    # Pull down on Today, Trends or the Ring tab does one thing: the same reads and the same "Sync now" as the
    # Ring tab's button. It asks the ring nothing of its own.
    today = (APP / "TodayView.swift").read_text(encoding="utf-8")
    body = re.search(r"enum PullToSync \{\n(.*?)\n\}\n", today, re.S).group(1)
    assert [line.strip() for line in body.splitlines()] == [
        "static func run(dash: DashboardModel, ring: RingSyncModel) async {",
        "dash.reload(store: ring.dashboardStore)",
        "if ring.hasRing { await ring.syncNowAndWait() }",
        "}",
    ]
    pulled = ".refreshable {\n                    await PullToSync.run(dash: dash, ring: ring)\n                }"
    for name in ["TodayView.swift", "TrendsScreen.swift", "RingScreen.swift"]:
        text = (APP / name).read_text(encoding="utf-8")
        assert text.count(".refreshable") == 1 and pulled in text, name
    for path in sorted(APP.glob("*.swift")):
        if path.name not in ("TodayView.swift", "TrendsScreen.swift", "RingScreen.swift"):
            assert ".refreshable" not in path.read_text(encoding="utf-8"), path.name
    # Trends says so while a sync runs, as Today does.
    assert 'PageHeader(title: "Trends", subtitle: pageSubtitle, updating: ring.isSyncing)' in (
        APP / "TrendsScreen.swift").read_text(encoding="utf-8")


def test_trends_says_why_a_sync_did_not_finish():
    # A pull down on Trends starts a sync, so Trends answers as Today does when the ring could not be reached:
    # Today's banner, straight under the page header. The Ring tab says it in its settings.
    today = " ".join(_code(APP / "TodayView.swift").split())
    trends = " ".join(_code(APP / "TrendsScreen.swift").split())
    banner = 'if let problem = ring.syncProblemText { Banner(text: problem, symbol: "link") }'
    assert banner in today
    assert 'PageHeader(title: "Trends", subtitle: pageSubtitle, updating: ring.isSyncing) ' + banner in trends
    shown = {path.name: _code(path).count("syncProblemText") for path in sorted(APP.glob("*.swift"))}
    assert {name: n for name, n in shown.items() if n} == {
        "RingSettingsSection.swift": 1, "RingSyncModel.swift": 1, "TodayView.swift": 1, "TrendsScreen.swift": 1}
    # Not while it looks for rings: the last sync's "couldn't find your ring" would read as the search's result.
    # Once the search is over its own result stands there, until a sync starts.
    assert ("if RingWording.showsSyncProblem(ring.syncProblem, finding: ring.isFinding, searched: ring.searched), "
            "let problem = ring.syncProblemText {" in " ".join(_code(APP / "RingSettingsSection.swift").split()))
    model = " ".join(_code(APP / "RingSyncModel.swift").split())
    assert "syncProblem = nil searched = false message = nil syncTask = Task {" in model
    # A sync that stopped early goes by the ring's newest level, looked up once that sync has stored its own.
    looked = "if result?.failure != nil { self.batteryAfterFailure = (try? await store.newestBattery()) ?? nil }"
    assert model.index("let result = await store.sync(") < model.index(looked) < model.index("self.finish(result,")
    assert "RingWording.text(for: syncProblem, batteryIsLow: batteryIsLow)" in model
    assert "BatteryStats.isLow(batteryAfterFailure, now: PhoneRingStore.wallNow())" in model
    # The first setup has its own words where the usual ones point to the Ring tab, which it doesn't show.
    assert "FirstSetup.problemText(ring.syncProblem" in _code(APP / "SetupView.swift")


def test_a_damaged_check_in_file_is_said_on_its_card():
    # As Daily tags and Personal experiments do: the old answers are kept aside, and the card says so.
    today = " ".join(_code(APP / "TodayView.swift").split())
    assert ("if let notice = contents.notice { ChartCaption(notice) } "
            'ChartCaption(CheckInFirst.prompt)') in today


def test_trends_words_its_spinner_while_no_day_is_loaded():
    # With no day list yet, the Trends header has no subtitle. While a sync runs it then says so in the words
    # Today's header uses for that state, so its small spinner never turns without a word beside it.
    today = (APP / "TodayView.swift").read_text(encoding="utf-8")
    words = re.search(r'PageHeader\(title: "Today", subtitle: dash\.busy \? "([^"]+)" : ', today).group(1)
    assert words == "Your ring is syncing\u2026"
    trends = (APP / "TrendsScreen.swift").read_text(encoding="utf-8")
    assert f'        guard dash.index != nil else {{ return ring.isSyncing ? "{words}" : nil }}\n' in trends
    assert trends.count("guard dash.index != nil else {") == 1


def test_local_config_is_ignored_and_not_tracked():
    assert "ios/RingDiary/Config/Local.xcconfig" in (HERE / ".gitignore").read_text().split()
    tracked = subprocess.run(["git", "-C", str(HERE), "ls-files", "ios"], capture_output=True, text=True).stdout
    if not tracked:
        pytest.skip("not a git checkout")
    assert "ios/RingDiary/Config/Local.xcconfig" not in tracked.split()
    assert not any(p.endswith(".mobileprovision") for p in tracked.split())


def test_a_phone_build_without_local_config_has_no_bundle_id():
    text = SHARED.read_text()
    assert re.search(r"^RING_BUNDLE_ID\[sdk=iphoneos\*\] =\s*$", text, re.M)
    assert re.search(r"^RING_BUNDLE_ID\[sdk=iphonesimulator\*\] = \S+", text, re.M)
    assert text.rstrip().endswith('#include? "Local.xcconfig"')   # last, so it wins


def _prefs(tmp_path, teams):
    p = tmp_path / "xcode.plist"
    p.write_bytes(plistlib.dumps({"IDEProvisioningTeamByIdentifier": {"acct": teams}}))
    return p


def _run(tmp_path, prefs, *extra):
    out = tmp_path / "Local.xcconfig"
    code = M.main(["--out", str(out), "--xcode-prefs", str(prefs), "--no-keychain", *extra])
    return code, out


def test_writes_the_personal_team_and_a_new_bundle_id(tmp_path, capsys):
    prefs = _prefs(tmp_path, [{"teamID": "AAAAA11111", "teamName": "Work", "isFreeProvisioningTeam": False},
                              {"teamID": "BBBBB22222", "teamName": "Me (Personal Team)", "isFreeProvisioningTeam": True}])
    code, out = _run(tmp_path, prefs)
    assert code == 0
    text = out.read_text()
    assert "DEVELOPMENT_TEAM = BBBBB22222\n" in text
    bundle = re.search(r"^RING_BUNDLE_ID = (\S+)$", text, re.M).group(1)
    assert re.fullmatch(r"local\.ringdiary\.[0-9a-f]{10}", bundle)


def test_never_overwrites_an_existing_file(tmp_path):
    prefs = _prefs(tmp_path, [{"teamID": "BBBBB22222", "isFreeProvisioningTeam": True}])
    out = tmp_path / "Local.xcconfig"
    out.write_text("RING_BUNDLE_ID = local.ringdiary.keepme\n")
    code, _ = _run(tmp_path, prefs)
    assert code == 0 and out.read_text() == "RING_BUNDLE_ID = local.ringdiary.keepme\n"


def test_two_paid_teams_need_a_choice(tmp_path, capsys):
    prefs = _prefs(tmp_path, [{"teamID": "AAAAA11111", "teamName": "One"}, {"teamID": "CCCCC33333", "teamName": "Two"}])
    code, out = _run(tmp_path, prefs)
    assert code == 1 and not out.exists()
    said = capsys.readouterr().out
    assert "AAAAA11111" in said and "CCCCC33333" in said
    code, out = _run(tmp_path, prefs, "--team", "CCCCC33333")
    assert code == 0 and "DEVELOPMENT_TEAM = CCCCC33333" in out.read_text()


def test_no_team_says_how_to_sign_in(tmp_path, capsys):
    code, out = _run(tmp_path, tmp_path / "missing.plist")
    assert code == 1 and not out.exists()
    assert "Xcode > Settings > Apple Accounts" in capsys.readouterr().out


def test_a_bad_team_id_is_refused(tmp_path):
    code, out = _run(tmp_path, tmp_path / "missing.plist", "--team", "abc")
    assert code == 2 and not out.exists()


def test_bundle_ids_differ():
    assert len({M.new_bundle_id() for _ in range(20)}) == 20


def test_the_current_xcode_key_wins_over_the_old_one(tmp_path):
    p = tmp_path / "xcode.plist"
    p.write_bytes(plistlib.dumps({
        "IDEProvisioningTeamByIdentifier": {"uuid": [{"teamID": "NEWNE11111", "isFreeProvisioningTeam": True}]},
        "IDEProvisioningTeams": {"old@example.com": [{"teamID": "OLDOL22222", "isFreeProvisioningTeam": True}]}}))
    assert [t["id"] for t in M.teams_from_xcode(p)] == ["NEWNE11111"]
    p.write_bytes(plistlib.dumps({"IDEProvisioningTeams": {"a": [{"teamID": "OLDOL22222", "isFreeProvisioningTeam": True}]}}))
    assert [t["id"] for t in M.teams_from_xcode(p)] == ["OLDOL22222"]


def test_team_can_be_corrected_without_a_new_bundle_id(tmp_path):
    out = tmp_path / "Local.xcconfig"
    out.write_text(M.text("AAAAA11111", "local.ringdiary.keepme0001") + "CUSTOM_SETTING = keep\n")
    code, _ = _run(tmp_path, tmp_path / "missing.plist", "--team", "BBBBB22222")
    text = out.read_text()
    assert code == 0 and "DEVELOPMENT_TEAM = BBBBB22222\n" in text
    assert "RING_BUNDLE_ID = local.ringdiary.keepme0001\n" in text
    assert "CUSTOM_SETTING = keep\n" in text


def test_team_id_rejects_trailing_newline_and_missing_bundle_id(tmp_path):
    code, out = _run(tmp_path, tmp_path / "missing.plist", "--team", "BBBBB22222\n")
    assert code == 2 and not out.exists()
    out.write_text("// RING_BUNDLE_ID = local.ringdiary.commented\n")
    code, _ = _run(tmp_path, tmp_path / "missing.plist", "--team", "BBBBB22222")
    assert code == 1


def _set_team(tmp_path, before):
    """--team BBBBB22222 on a Local.xcconfig that holds `before`: (exit code, the file afterwards)."""
    out = tmp_path / "Local.xcconfig"
    out.write_text(before)
    code, _ = _run(tmp_path, tmp_path / "missing.plist", "--team", "BBBBB22222")
    return code, out.read_text()


def test_team_is_set_on_every_plain_line_and_nothing_else_changes(tmp_path):
    bundle = "RING_BUNDLE_ID = local.ringdiary.keepme0001"
    # A build takes the last assignment, so every plain DEVELOPMENT_TEAM line gets the new team.
    code, text = _set_team(tmp_path, f"DEVELOPMENT_TEAM = AAAAA11111\n{bundle}\nDEVELOPMENT_TEAM = CCCCC33333\n")
    assert code == 0 and text == f"DEVELOPMENT_TEAM = BBBBB22222\n{bundle}\nDEVELOPMENT_TEAM = BBBBB22222\n"
    # Blank lines, indentation, a comment after a value, a commented-out line, a longer name, a bundle id
    # set for some builds only and a missing last line break all stay as they were.
    before = (f"// head\n{bundle} // never change\nRING_BUNDLE_ID[sdk=iphonesimulator*] = local.example.sim\n\n\n   \n"
              "// DEVELOPMENT_TEAM = ZZZZZ99999\n\t DEVELOPMENT_TEAM=AAAAA11111 // my team\n"
              "DEVELOPMENT_TEAM_NAME = Someone\nOTHER = 1")
    code, text = _set_team(tmp_path, before)
    assert code == 0 and text == before.replace("\t DEVELOPMENT_TEAM=AAAAA11111 // my team",
                                                "\t DEVELOPMENT_TEAM = BBBBB22222 // my team")
    # No team line: one is added as the last line, after a line break when the file ended without one.
    code, text = _set_team(tmp_path, bundle)
    assert code == 0 and text == f"{bundle}\nDEVELOPMENT_TEAM = BBBBB22222\n"
    code, text = _set_team(tmp_path, f"{bundle}\nOTHER = 1\n")
    assert code == 0 and text == f"{bundle}\nOTHER = 1\nDEVELOPMENT_TEAM = BBBBB22222\n"
    # The file the tool writes itself: only the team differs.
    code, text = _set_team(tmp_path, M.text("AAAAA11111", "local.ringdiary.keepme0001"))
    assert code == 0 and text == M.text("BBBBB22222", "local.ringdiary.keepme0001")


def test_team_is_not_set_when_the_file_cannot_be_changed_safely(tmp_path, capsys):
    bundle = "RING_BUNDLE_ID = local.ringdiary.keepme0001"
    # A team set for some builds only: no guess about which line a build takes; the file is left alone.
    for before, lines in [(f"DEVELOPMENT_TEAM = AAAAA11111\n{bundle}\nDEVELOPMENT_TEAM[sdk=iphoneos*] = CCCCC33333\n", "3"),
                          (f"DEVELOPMENT_TEAM[sdk=iphoneos*][arch=arm64] = CCCCC33333\n{bundle}\n"
                           "  DEVELOPMENT_TEAM[config=Debug]=CCCCC33333\n", "1, 3")]:
        code, text = _set_team(tmp_path, before)
        assert code == 1 and text == before
        assert f"Local.xcconfig sets DEVELOPMENT_TEAM for some builds only (line {lines})" in capsys.readouterr().out
    # No bundle id with a value. An empty one does not take the next line as its value.
    for before in ["RING_BUNDLE_ID =\nDEVELOPMENT_TEAM=AAAAA11111\n", "", "DEVELOPMENT_TEAM = AAAAA11111\n",
                   "// RING_BUNDLE_ID = local.ringdiary.commented\n", "RING_BUNDLE_ID = // gone\n"]:
        code, text = _set_team(tmp_path, before)
        assert code == 1 and text == before
        assert "Local.xcconfig has no RING_BUNDLE_ID line with a value" in capsys.readouterr().out


def _set_team_in_bytes(tmp_path, before):
    """As _set_team, for a file given and read back byte for byte."""
    out = tmp_path / "Local.xcconfig"
    out.write_bytes(before)
    code, _ = _run(tmp_path, tmp_path / "missing.plist", "--team", "BBBBB22222")
    return code, out.read_bytes()


def test_a_byte_order_mark_in_front_of_the_file_is_not_read_as_part_of_its_first_line(tmp_path, capsys):
    mark, bundle = b"\xef\xbb\xbf", b"RING_BUNDLE_ID = local.ringdiary.keepme0001"
    # The bundle id on the first line, behind the mark: the file has one, so the team is set. The mark and every
    # other byte stay, a character outside ASCII among them.
    rest = "\nDEVELOPMENT_TEAM = AAAAA11111 // my team …\nOTHER = 1\n".encode("utf-8")
    code, data = _set_team_in_bytes(tmp_path, mark + bundle + rest)
    assert code == 0 and data == mark + bundle + rest.replace(b"AAAAA11111", b"BBBBB22222")
    assert "set the team in Local.xcconfig to BBBBB22222; the bundle id is unchanged" in capsys.readouterr().out
    # No team line: one is added as the last line.
    code, data = _set_team_in_bytes(tmp_path, mark + bundle)
    assert code == 0 and data == mark + bundle + b"\nDEVELOPMENT_TEAM = BBBBB22222\n"
    # The team on the first line, behind the mark: it is set there, and because the tool cannot know whether a
    # build reads a line that starts with the mark, the team is the last line too. A second run adds no third.
    code, data = _set_team_in_bytes(tmp_path, mark + b"  DEVELOPMENT_TEAM=AAAAA11111 // mine\n" + bundle + b"\n")
    twice = mark + b"  DEVELOPMENT_TEAM = BBBBB22222 // mine\n" + bundle + b"\nDEVELOPMENT_TEAM = BBBBB22222\n"
    assert code == 0 and data == twice
    code, data = _set_team_in_bytes(tmp_path, twice.replace(b"BBBBB22222", b"CCCCC33333"))
    assert code == 0 and data == twice
    # The same file without the mark: the team is set on its line and nothing is added.
    code, data = _set_team_in_bytes(tmp_path, b"  DEVELOPMENT_TEAM=AAAAA11111 // mine\n" + bundle + b"\n")
    assert code == 0 and data == b"  DEVELOPMENT_TEAM = BBBBB22222 // mine\n" + bundle + b"\n"
    # A comment behind the mark and the team on the second line: set there, and nothing is added.
    code, data = _set_team_in_bytes(tmp_path, mark + b"// head\nDEVELOPMENT_TEAM = AAAAA11111\n" + bundle + b"\n")
    assert code == 0 and data == mark + b"// head\nDEVELOPMENT_TEAM = BBBBB22222\n" + bundle + b"\n"
    # A team for some builds only is a reason to leave the file alone behind the mark too.
    before = mark + b"DEVELOPMENT_TEAM[sdk=iphoneos*] = CCCCC33333\n" + bundle + b"\nDEVELOPMENT_TEAM = AAAAA11111\n"
    code, data = _set_team_in_bytes(tmp_path, before)
    assert code == 1 and data == before
    assert "Local.xcconfig sets DEVELOPMENT_TEAM for some builds only (line 1)" in capsys.readouterr().out
    # So is a file with no bundle id that has a value.
    for before in [mark, mark + b"RING_BUNDLE_ID =\nDEVELOPMENT_TEAM = AAAAA11111\n", mark + b"// " + bundle + b"\n"]:
        code, data = _set_team_in_bytes(tmp_path, before)
        assert code == 1 and data == before
        assert "Local.xcconfig has no RING_BUNDLE_ID line with a value" in capsys.readouterr().out
    # Only in front of the file is it a mark. Anywhere else it is a character of its line like any other: that line
    # is no team line and stays as it is, and the team is added as the last line.
    odd = bundle + b"\n" + mark + b"DEVELOPMENT_TEAM = AAAAA11111\n"
    code, data = _set_team_in_bytes(tmp_path, odd)
    assert code == 0 and data == odd + b"DEVELOPMENT_TEAM = BBBBB22222\n"


def test_the_team_is_set_whatever_text_encoding_the_shell_names(tmp_path):
    # The tool run as a program, with language settings that name plain ASCII: the file is still read and written
    # as UTF-8, so its byte order mark is seen and a character outside ASCII comes back as it was.
    out = tmp_path / "Local.xcconfig"
    before = "\ufeffRING_BUNDLE_ID = local.ringdiary.keepme0001 // never change …\nDEVELOPMENT_TEAM = AAAAA11111\n"
    out.write_bytes(before.encode("utf-8"))
    env = os.environ | {"LC_ALL": "C", "PYTHONUTF8": "0", "PYTHONCOERCECLOCALE": "0", "PYTHONDONTWRITEBYTECODE": "1"}
    run = subprocess.run([sys.executable, M.__file__, "--out", str(out), "--xcode-prefs", str(tmp_path / "missing.plist"),
                          "--no-keychain", "--team", "BBBBB22222"], env=env, capture_output=True, text=True)
    assert (run.returncode, run.stderr) == (0, "")
    assert run.stdout == "set the team in Local.xcconfig to BBBBB22222; the bundle id is unchanged\n"
    assert out.read_bytes() == before.replace("AAAAA11111", "BBBBB22222").encode("utf-8")


def test_a_file_that_is_not_utf8_text_is_left_as_it_is(tmp_path, capsys):
    # One byte that is no UTF-8 (a letter saved in an older encoding), and a file saved as UTF-16: the tool says so
    # and changes nothing, rather than stop with an error of its own or guess at the letters.
    settings = "RING_BUNDLE_ID = local.ringdiary.keepme0001\nDEVELOPMENT_TEAM = AAAAA11111\n"
    for before in [b"// \xe9\n" + settings.encode("ascii"), settings.encode("utf-16")]:
        code, data = _set_team_in_bytes(tmp_path, before)
        assert code == 1 and data == before
        assert capsys.readouterr().out == "Local.xcconfig is not UTF-8 text, so it is left as it is.\n"


def test_the_screenshot_script_ends_as_it_would_when_its_folder_cannot_be_removed(tmp_path):
    # Off CI the script works in a folder of its own and removes it when it ends. A folder that cannot be removed
    # (something still writing into it) must not turn a good run into a failed one, or a failed build's 65 into 1.
    text = SCREENSHOTS.read_text(encoding="utf-8")
    assert """  trap '[ -z "$WORK_TMP" ] || rm -rf "$WORK_TMP" || true' EXIT\n""" in text
    assert text.count("\n  trap ") == 1 and "\ntrap " not in text
    if shutil.which("bash") is None:
        pytest.skip("no bash")
    head = text.split('mkdir -p "$WORK"', 1)[0]   # the start of the script, up to and including the trap
    head = head.replace('OUT="${1:-screenshots}"\nmkdir -p "$OUT"\n', "")
    assert "$OUT" not in head and "mktemp -d" in head
    env = {k: v for k, v in os.environ.items() if k != "RUNNER_TEMP"} | {"TMPDIR": str(tmp_path)}
    for ending, expected in [("exit 0", 0), ("exit 65", 65), ("false", 1)]:
        script = head + "rm() { return 1; }\n" + ending + "\n"   # an rm that always fails
        assert subprocess.run(["bash", "-c", script], env=env).returncode == expected, ending
    assert len(list(tmp_path.iterdir())) == 3   # each run made its folder there, and the failing rm left it


def _simulator_pick(devices):
    """What tools/ios_screenshots.sh picks from a made-up answer of `simctl list devices available -j`, given as
    {runtime: [device names]}: (exit code, (name, runtime) of the pick or None, what it wrote as an error).

    Only the script's own lines of Python are run, by this Python; the script itself never is."""
    text = SCREENSHOTS.read_text(encoding="utf-8")
    assert text.count("\nUDID=$(xcrun simctl list devices available -j | python3 -c '\n") == 1
    code = re.search(r"\| python3 -c '\n(.*?)'\)\necho \"simulator: \$UDID\"\n", text, re.S).group(1)
    assert "'" not in code   # it stands between single quotes in the script
    made = {f"made-up {k}.{i}": (name, runtime) for k, (runtime, names) in enumerate(devices.items())
            for i, name in enumerate(names)}
    listing = {"devices": {runtime: [] for runtime in devices}}
    for udid, (name, runtime) in made.items():
        listing["devices"][runtime].append({"name": name, "udid": udid, "state": "Shutdown", "isAvailable": True})
    run = subprocess.run([sys.executable, "-c", code], input=json.dumps(listing), capture_output=True, text=True)
    return run.returncode, made.get(run.stdout.strip()), run.stderr.strip()


def test_the_screenshot_script_picks_the_newest_runtimes_largest_iphone():
    # The pictures are taken on the largest iPhone of the newest iOS runtime, as the script's comment says. simctl
    # gives a name and no screen size, so the size is read from the name. Made-up device lists only.
    new, old = "com.apple.CoreSimulator.SimRuntime.iOS-26-0", "com.apple.CoreSimulator.SimRuntime.iOS-18-6"

    def picked(devices):
        code, pick, said = _simulator_pick(devices)
        assert code == 0 and said == " ".join(pick), (code, pick, said)
        turned = {runtime: names[::-1] for runtime, names in reversed(list(devices.items()))}
        assert _simulator_pick(turned)[1] == pick   # the order of the list changes nothing
        return pick

    # A list as Xcode installs it: the newest generation's Pro Max, on the newest runtime.
    assert picked({old: ["iPhone 16", "iPhone 16 Plus", "iPhone 16 Pro", "iPhone 16 Pro Max", "iPhone SE (3rd generation)"],
                   new: ["iPhone 17", "iPhone 17 Pro", "iPhone 17 Pro Max", "iPhone Air", "iPhone 16e"]}) == (
        "iPhone 17 Pro Max", new)
    # The newest generation has no Pro Max: the older Pro Max is still the largest. (The generation counted first
    # before, and the pick was the smaller "iPhone 17 Pro".)
    assert picked({new: ["iPhone 16 Pro Max", "iPhone 17", "iPhone 17 Pro"]}) == ("iPhone 16 Pro Max", new)
    assert picked({new: ["iPhone 16 Pro Max", "iPhone 17"]}) == ("iPhone 16 Pro Max", new)
    # Two generations of one size: the newer one.
    assert picked({new: ["iPhone 16 Pro Max", "iPhone 17 Pro Max", "iPhone 17 Pro"]}) == ("iPhone 17 Pro Max", new)
    assert picked({new: ["iPhone 16", "iPhone 17", "iPhone 16e"]}) == ("iPhone 17", new)
    # No Max: a Plus, then an Air, then a Pro, then a plain iPhone; a mini or an SE only when nothing else is there.
    assert picked({new: ["iPhone 17 Pro", "iPhone 16 Plus", "iPhone Air", "iPhone 17"]}) == ("iPhone 16 Plus", new)
    assert picked({new: ["iPhone 17 Pro", "iPhone Air", "iPhone 17"]}) == ("iPhone Air", new)
    assert picked({new: ["iPhone 17", "iPhone 16 Pro", "iPhone 16e"]}) == ("iPhone 16 Pro", new)
    assert picked({new: ["iPhone SE (3rd generation)", "iPhone 13 mini", "iPhone 13"]}) == ("iPhone 13", new)
    assert picked({new: ["iPhone SE (3rd generation)", "iPhone 13 mini"]}) == ("iPhone 13 mini", new)
    # The runtime counts before the phone, by its numbers: 26.0 is newer than 18.10, which is newer than 18.6.
    assert picked({old: ["iPhone 16 Pro Max"], new: ["iPhone 16e"]}) == ("iPhone 16e", new)
    later = "com.apple.CoreSimulator.SimRuntime.iOS-18-10"
    assert picked({later: ["iPhone 16"], old: ["iPhone 16 Pro Max"]}) == ("iPhone 16", later)
    # Only an iPhone on an iOS runtime is taken: a tablet with "Pro" in its name and a watch's runtime are not.
    assert picked({new: ["iPad Pro 13-inch", "iPhone 16e"], old: ["iPhone 16 Pro Max"],
                   "com.apple.CoreSimulator.SimRuntime.watchOS-27-0": ["Watch 46mm"]}) == ("iPhone 16e", new)
    # Two of one name: still one answer, whichever way the list is turned.
    assert picked({new: ["iPhone 17 Pro Max", "iPhone 17 Pro Max"]})[0] == "iPhone 17 Pro Max"
    # No iPhone at all: the script stops there and says why.
    for none in [{}, {new: []}, {new: ["iPad Pro 13-inch"], "com.apple.CoreSimulator.SimRuntime.watchOS-27-0": ["Watch 46mm"]}]:
        assert _simulator_pick(none) == (1, None, "no available iPhone simulator found")


# ---------------------------------------------------------------- the phone's own backups (Ring tab > Settings > Your backups)

BACKUP_APP_FILES = ["PhoneBackupFiles.swift", "PhoneBackupModel.swift", "BackupSection.swift"]
RINGSTORE = HERE / "ios" / "RingKit" / "Sources" / "RingStore"


def _code(path: Path) -> str:
    """Swift source without // comments."""
    return "\n".join(line.split("//", 1)[0] for line in path.read_text().splitlines())


def _function(code: str, name: str) -> str:
    """The text of `func name(` up to the next `func ` (or the end)."""
    start = code.index(f"func {name}(")
    end = code.find("func ", start + 5)
    return code[start:] if end < 0 else code[start:end]


def test_backup_code_never_talks_to_the_ring():
    for name in BACKUP_APP_FILES:
        code = _code(APP / name)
        for word in ("runSync", "SyncEngine", "RingLink", "CoreBluetooth", "makeLink", "findRing", ".sync("):
            assert word not in code, (name, word)


def test_backup_code_changes_files_only_through_its_rules():
    # In the app, each file change has one place: the marker and the copy are created only under a new
    # name, a rename never goes over an existing name, the swap is only `replace` (which RingStore calls
    # for this install's own copy only), and there are two removals: the snapshot's own temporary folder, and
    # `remove` (which RingStore's clearing calls for this install's own old copies only).
    code = _code(APP / "PhoneBackupFiles.swift")
    # Reading a copy back out of the folder is no change to it: a coordinated read, to a local path.
    out = _function(code, "copyOut")
    assert "coordinate(readingItemAt: file(name)" in out and "writingItemAt" not in out
    assert out.count("copyItem(") == 1 and "copyItem(at: url, to: URL(fileURLWithPath: path))" in out
    code = code.replace(out, "")
    for call, owner in (("contents.write(", "create"), ("copyItem(", "copy"), ("moveItem(", "rename"),
                        ("replaceItemAt(", "replace"), ("removeItem(at: url)", "remove"), ("removeItem(at: work)", "removeSnapshot")):
        assert len(re.findall(r"(?<!\w)" + re.escape(call), code)) == 1, call
        assert re.search(r"(?<!\w)" + re.escape(call), _function(code, owner)), (call, owner)
    assert ".withoutOverwriting" in _function(code, "create")
    assert len(re.findall(r"(?<!\w)removeItem\(", code)) == 2 and code.count(".forDeleting") == 1
    assert "removeItem(" not in _code(APP / "PhoneBackupModel.swift")
    assert "removeItem(" not in _code(APP / "BackupSection.swift")
    # The save never writes the real name directly: it copies to the temporary name and renames, or swaps only
    # after `isOwnCopy`. It removes nothing.
    save = _code(RINGSTORE / "PhoneBackupSave.swift")
    protocol = save[save.index("public protocol PhoneBackupFolderAccess"):save.index("public enum PhoneBackupProblem")]
    # One call removes a file, and it names its digest and the digest of the copy that holds all of it. A folder that doesn't
    # implement it removes nothing.
    named = "func remove(_ name: String, expecting digest: String, while keeper: String, has keeperDigest: String) throws"
    assert re.findall(r"(?i)func (?:remove|delete)\w*\(.*", protocol) == [named, named + " {"]
    assert named + " {\n        throw PhoneBackupCannot()\n    }" in protocol
    assert ".remove(" not in save
    body = _function(save, "save")
    assert "access.copy(localFile: copy.path, to: temp)" in body
    assert "access.rename(temp, to: plan.name.fileName)" in body
    # The swap always names the digest the file must still have; the app checks it inside the same
    # coordinated write as the swap, before `replaceItemAt`.
    assert "access.replace(plan.name.fileName, with: temp, expecting: expected)" in body
    assert "access.replace(plan.name.fileName, with: temp)" not in body
    assert "func replace(_ name: String, with from: String, expecting digest: String) throws" in protocol
    swap = _function(code, "replace")
    assert swap.index("fileDigest(at: destination) == digest") < swap.index("replaceItemAt(")
    assert "throw PhoneBackupFileChanged()" in swap
    assert "isOwnCopy" in _function(save, "plan")


def test_D10_a_backup_is_deleted_in_one_place_only_and_with_its_bytes_checked():
    # The removal checks the bytes of the file and of the newer copy inside its own coordinated access, right before it.
    files = _code(APP / "PhoneBackupFiles.swift")
    remove = _function(files, "remove")
    assert "coordinate(readingItemAt: file(keeper), options: [], writingItemAt: file(name), options: .forDeleting" in remove
    assert (remove.index("coordinate(") < remove.index("fileDigest(at: newer)) == keeperDigest else { throw PhoneBackupKeeperChanged() }")
            < remove.index("fileDigest(at: url) == digest else { throw PhoneBackupFileChanged() }")
            < remove.index("removeItem(at: url)"))
    # One caller in RingStore, after the place, the record and everything in the copy were looked at.
    callers = {p.name: _code(p).count(".remove(name") for p in sorted((HERE / "ios").glob("*/Sources/**/*.swift"))}
    callers |= {p.name: _code(p).count(".remove(") for p in (APP / "PhoneBackupFiles.swift", APP / "PhoneBackupModel.swift")}
    assert {name: n for name, n in callers.items() if n} == {"PhoneBackupClearing.swift": 1}
    clearing = _code(RINGSTORE / "PhoneBackupClearing.swift")
    run = clearing[clearing.index("func run("):]
    steps = ["PhoneBackupRetention.pastTheirPlace(", "$0.stays != true && $0.day < keeper.day",
             "PhoneBackupComparison(keeper: keeperName, digest: keeperDigest, in: access,", "let digest = copy.fileSHA256, !digest.isEmpty",
             "copy.damage == keeper.damage", "access.isOnThisPhone(name)", "comparison.look(into: name, digest: digest", "case .held:",
             "guard isStillOurs() else { return cleared }", "access.remove(name, expecting: digest, while: keeperName, has: keeperDigest)"]
    assert [run.index(step) for step in steps] == sorted(run.index(step) for step in steps)
    # Only there an answer changed since doesn't count.
    clear, save = _function(files, "clearOut"), _function(files, "save")
    assert files.count("PhoneBackupClearing.run(") == 1 and "PhoneBackupClearing.run(" in clear
    assert "changedSince: true)" in clear and "changedSince: false)" in save and files.count("changedSince: true") == 1
    # The app runs it only with the switch on, only for the sake of the copy from before the new one, once that has left the
    # phone, and only once the new copy is on record: without a record that copy would never count as this phone's own again,
    # and closing the app in between would shut the whole day.
    model = _code(APP / "PhoneBackupModel.swift")
    saving = _function(model, "save")
    assert (saving.index("PhoneBackupFiles.save(") < saving.index("keep(state.recordingSuccess(") < saving.index("if daily, let keeper {") < saving.index("await clearOut(keeper: keeper,")
            < saving.index("isSaving = false", saving.index("await clearOut(")))
    assert saving.index("let keeper = await refreshUploadNotice()") < saving.index("store.writeBackup(")
    upload = _function(model, "refreshUploadNotice")
    assert "PhoneBackupPolicy.clearsOut(lastCopy: copy, fileBytes: upload.bytes, isInCloud: upload.isInCloud," in upload
    assert "return clearsOut ? Self.written(copy) : nil" in upload and upload.count("return ") == upload.count("return nil") + 1
    # Whether the folder is in iCloud is iOS's answer. None is not "no".
    state = _function(files, "upload")
    assert ".isUbiquitousItemKey]" in state and "isInCloud: values.isUbiquitousItem)" in state and "isInCloud: nil)" in state
    assert model.count("await clearOut(") == 1 and model.count("PhoneBackupFiles.clearOut(") == 1
    # What stays is written down, and a restore marks everything saved before it, before it adds anything.
    assert "state.recordingCleared(folder: keeper.folder, removed: done.removed.map(\\.day), staying: done.staying.map(\\.day))" in model
    assert "stays: copy.stays)" in model and "stays: s.written.stays)" in model
    restore = _function(_code(APP / "RingSyncModel.swift"), "restorePhoneBackup")
    assert restore.index("backups.noteRestore()") < restore.index("store.importPhoneBackup(")
    assert "keep(state.recordingRestore())" in _function(model, "noteRestore")


def test_a_backup_by_itself_comes_once_a_day_after_a_sync():
    model = _code(APP / "PhoneBackupModel.swift")
    by_itself = _function(model, "backUpByItself")
    assert "PhoneBackupPolicy.byItself(on: daily, synced: synced, foreground: UIApplication.shared.applicationState == .active," in by_itself
    assert "!isDemo, !isSaving, !deleting" in by_itself and "problem" not in by_itself
    assert by_itself.index("else { return }") < by_itself.index("save(store, in: bookmark, byItself: true)")
    # It says nothing when a sync got in its way or there is nothing to save.
    save = _function(model, "save") + model[model.index("private func finishBusy("):]
    assert save.count("finishBusy(says: !byItself)") == 2 and "if !byItself { problem = PhoneBackupWording.problem(.noData) }" in save
    # Someone who leaves the app then doesn't cut it off.
    assert save.index('BackgroundGrace.begin("Your backups")') < save.index("Task {") < save.index("defer { grace.end() }")
    calls = {p.name: _code(p).count("backUpByItself(") for p in sorted(APP.glob("*.swift"))}
    assert {name: n for name, n in calls.items() if n} == {"PhoneBackupModel.swift": 1, "RingSyncModel.swift": 3}
    ring = _function(_code(APP / "RingSyncModel.swift"), "backUpByItself")
    assert "!isDemo, !DeleteAllRun.shared.blocksWork, !Self.pretendsRings" in ring
    # On for a folder chosen since 0.7.6, whose alert says it. With a folder from before it is off, and that is written down at
    # the first start, so picking the same folder again doesn't turn it on.
    legacy = "if hasFolder, !deleting, defaults.object(forKey: Key.daily) == nil { defaults.set(false, forKey: Key.daily) }"
    start = model[model.index("    init() {"):model.index("var hasFolder: Bool")]
    assert start.index("folderName = defaults.data(") < start.index(legacy) < start.index("daily = defaults.bool(forKey: Key.daily)")
    # Once off, it is off in the next folder too.
    assert "setDaily(dailyOnceChosen)" in _function(model, "startUsing") and model.count("setDaily(") == 2
    assert "var dailyOnceChosen: Bool { defaults.object(forKey: Key.daily) as? Bool ?? true }" in model
    section = _code(APP / "BackupSection.swift")
    assert "Toggle(PhoneBackupWording.daily, isOn: Binding(get: { backups.daily }, set: { backups.setDaily($0) }))" in section
    # Not while one is being saved: the clearing out after it goes by the switch.
    toggle = section[section.index("Toggle(PhoneBackupWording.daily"):section.index("                codeRows\n")]
    assert ".disabled(backups.isSaving)" in toggle
    assert "backups.daily ? PhoneBackupWording.footerOnDaily : PhoneBackupWording.footerOn" in section
    assert "alertMessage(databaseBytes: databaseBytes, daily: backups.dailyOnceChosen)" in section


def test_today_says_when_the_last_backup_is_old():
    # Only on today's own page, not over the night, and never in sample mode.
    today = _code(APP / "TodayView.swift")
    assert today.count("if !shown.nightPage, shownDay == index.today { OverdueBackupNote(backups: ring.backups) }") == 1
    line = _function(_code(APP / "PhoneBackupModel.swift"), "overdueLine")
    assert "guard !isDemo else { return nil }" in line and "PhoneBackupPolicy.overdue(hasFolder: hasFolder, state: state" in line
    note = _code(APP / "BackupSection.swift")
    note = note[note.index("struct OverdueBackupNote"):note.index("enum BackupSheet")]
    assert "backups.overdueLine(now: Date())" in note and "Ink.secondary" in note and "Status." not in note


def test_a_backup_never_takes_the_place_of_a_fuller_one():
    # Issue 282: the snapshot's own readings decide whether there is anything to save, before a key is asked for and
    # before the folder is touched, and an empty one is removed without counting as a failed or a good backup.
    model = _code(APP / "PhoneBackupModel.swift")
    assert "save(store, in: bookmark, byItself: false)" in _function(model, "backUpNow")
    backup = _function(model, "save")
    empty = backup[backup.index("guard copy.hasReadings else {"):]
    empty = empty[:empty.index("return")]
    assert "PhoneBackupFiles.removeSnapshot(copy)" in empty and "PhoneBackupWording.problem(.noData)" in empty
    assert "isSaving = false" in empty and "keep(" not in empty
    assert (backup.index("store.writeBackup(") < backup.index("guard copy.hasReadings") < backup.index("BackupKeychain.current(codeKeyID:")
            < backup.index("PhoneBackupFiles.save(locked, plain: copy,"))
    # The save looks into the earlier copy, with the unlocked snapshot and every key this phone holds.
    save = _function(_code(APP / "PhoneBackupFiles.swift"), "save")
    assert "PhoneBackupComparison(snapshotPath: plain.path, keys: BackupKeychain.all()," in save
    assert "BackupEntries.holdsAll(of: $0, in: $1, changedSince: false)" in save
    # The unlocked snapshot is still there then, and for the clearing out: only the backup's own end removes it.
    assert (backup.index("return", backup.index("codeKeyMissing = true")) < backup.index("defer { PhoneBackupFiles.removeSnapshot(copy) }")
            < backup.index("PhoneBackupFiles.save(locked"))
    # A copy that was kept is named once under "Last backup", until the next backup starts.
    assert "keptNotice = s.setAsideName.map(PhoneBackupWording.kept)" in backup
    assert backup.index("keptNotice = nil") < backup.index("Task {")
    assert "keptNotice = nil" in _function(model, "stop") and "keptNotice = nil" in _function(model, "startUsing")
    assert "startUsing(picked)" in _function(model, "chooseFolder")
    section = _code(APP / "BackupSection.swift")
    assert section.count("keptRow") == 2 and "if let notice = backups.keptNotice {" in section


def test_backup_is_never_a_plain_file_copy():
    assert "sqlite3_backup_init(" in _code(RINGSTORE / "SQLite.swift")
    assert "backup(intoNewFileAt:" in _code(RINGSTORE / "PhoneBackup.swift")
    assert "copyItem" not in _code(APP / "PhoneRingStore.swift")
    for name in ("PhoneBackupFiles.swift", "PhoneBackupModel.swift", "BackupSection.swift"):
        assert "ring.db" not in _code(APP / name), name


def test_no_backup_from_the_background():
    code = _code(APP / "RingSyncModel.swift")
    background = code[code.index("func backgroundRefresh("):]
    background = background[:background.index("\n    }\n")]
    assert "backup" not in background.lower()
    # Back up now runs only from the person's tap, their folder choice or a recovery code they saved: nothing else calls
    # it. Call sites are counted, so a further (automatic) call in one of these files fails too.
    calls = [p.name for p in sorted(APP.glob("*.swift")) if "backUpNow(" in _code(p)]
    assert calls == ["BackupSection.swift", "PhoneBackupModel.swift", "RingSyncModel.swift"]
    # The tap: `ring.backUpNow()` once, in BackupSection only.
    for path in sorted(APP.glob("*.swift")):
        assert _code(path).count("ring.backUpNow()") == (1 if path.name == "BackupSection.swift" else 0), path.name
    assert _code(APP / "BackupSection.swift").count("backUpNow(") == 1
    # RingSyncModel: its definition, the one forwarding call inside it and the one after a recovery code; the folder
    # choice is passed on once, inside chooseBackupFolder.
    sync = _code(APP / "RingSyncModel.swift")
    assert sync.count("backUpNow(") == 3
    assert "if backups.needsCopyForCode { backUpNow() }" in _function(sync, "backUpForCode")
    assert sync.count("func backUpNow()") == 1
    assert _function(sync, "backUpNow").count("backups.backUpNow(") == 1
    assert sync.count("chooseFolder(") == 1
    assert _function(sync, "chooseBackupFolder").count("backups.chooseFolder(") == 1
    # PhoneBackupModel: its definition, the policy's decision, and its own calls only inside chooseFolder and goOn
    # (the first backup right after the person chose the folder, or brought a history back and goes on in its folder).
    model = _code(APP / "PhoneBackupModel.swift")
    assert model.count("backUpNow(") == 4
    assert model.count("func backUpNow(store:") == 1
    assert model.count("PhoneBackupPolicy.backUpNow(") == 1
    assert model.count("backUpNow(store:") == 3
    assert _function(model, "chooseFolder").count("backUpNow(store:") == 1
    assert _function(model, "goOn").count("backUpNow(store:") == 1
    # Going on with a folder comes only from "Yes, bring it back", after the history is on the phone.
    assert sync.count("backups.goOn(") == 1 and "backups.goOn(" in _function(sync, "goOnSaving")
    goes_on = {p.name: _code(p).count("ring.goOnSaving(") for p in sorted(APP.glob("*.swift"))}
    assert {name: n for name, n in goes_on.items() if n} == {"RestoreModel.swift": 1}
    bring_back = _function(_code(APP / "RestoreModel.swift"), "bringBack")
    assert bring_back.index("ring.restorePhoneBackup(") < bring_back.index("case .done(") < bring_back.index("ring.goOnSaving(")
    assert "if goesOn," in bring_back and "let goesOn = offersFolder && keepsFolder" in bring_back
    # The folder choice comes only from the Settings page's folder picker.
    choose = {p.name: _code(p).count("chooseBackupFolder(") for p in sorted(APP.glob("*.swift"))}
    assert {name: n for name, n in choose.items() if n} == {"SettingsPage.swift": 1, "RingSyncModel.swift": 1}
    assert "UIApplication.shared.applicationState == .active" in _code(APP / "PhoneBackupModel.swift")
    # A history that can't be used (newer version, can't open): the buttons are off and a backup that can't
    # run says why instead of doing nothing (rules and tests in StoreAvailability, RingDiaryCore).
    assert "!StoreAvailability.canBackUp(ring.syncProblem)" in _code(APP / "BackupSection.swift")
    assert "StoreAvailability.canSync(ring.syncProblem)" in _code(APP / "RingScreen.swift")
    assert "switch TodaySource.shown(source, problem: ring.syncProblem) {" in _code(APP / "TodayView.swift")
    backup = _function(model, "backUpNow")
    assert "guard let store else {\n            problem = unavailable ?? StoreAvailability.backupBlockedLine(nil)" in backup
    assert "unavailable: now.unavailable" in _function(model, "chooseFolder")
    # Codex: the first backup after Choose folder reads the store after the folder check (a retry may have
    # opened it meanwhile), never one captured before it.
    assert "backUpNow(store: now.store," in _function(model, "chooseFolder")
    # Codex: fragments alone would pass with current() moved above the folder check. `current()` is called
    # exactly once, after the awaited check, and nothing before the check reads a store.
    choose_body = _function(model, "chooseFolder")
    check_at = choose_body.index("await SummaryModel.runBlockingIO")
    assert choose_body.count("current()") == 1
    assert choose_body.index("let now = current()") > check_at
    before_check = choose_body[choose_body.index(") {") + 3:check_at]
    assert "store" not in before_check.lower()
    assert "func chooseFolder(_ url: URL,\n                      current:" in model
    assert "(store: self?.store, hasData:" in _function(sync, "chooseBackupFolder")
    assert "unavailable: backupUnavailableLine" in _function(sync, "backUpNow")


def test_backups_add_no_entitlement_or_extension():
    # Backups use only the folder the person picks: no iCloud entitlement and no target of their own. The only
    # entitlements files are the app's (test_app_entitlements_stay_within_the_allow_list) and the widget's
    # (test_widget_entitlements_are_exact), and the only targets are the app and the widget.
    assert sorted((HERE / "ios").rglob("*.entitlements")) == sorted([ENTITLEMENTS, WIDGET_ENTITLEMENTS])
    for path in (ENTITLEMENTS, WIDGET_ENTITLEMENTS):
        assert "icloud" not in path.read_text().lower(), path.name
    text = PBXPROJ.read_text()
    targets = _objects(text, "PBXNativeTarget").values()
    assert sorted(re.search(r"\n\t\t\tname = (\w+);\n", body).group(1) for body in targets) == ["RingDiary", "RingWidget"]
    assert text.count("isa = PBXNativeTarget;") == 2
    assert "com.apple.developer.icloud" not in text


def test_privacy_lists_every_backup_file():
    privacy = (HERE / "docs" / "PRIVACY.md").read_text()
    for name in ("ring-phone-<date>.db", "roshi-ring-backups.json"):
        assert name in privacy, name


def test_docs_do_not_call_a_shipped_feature_missing():
    # Your backups and the widget come with the app. The guides said for weeks that neither was on a phone.
    for doc in [HERE / "README.md", HERE / "SECURITY.md", *sorted((HERE / "docs").glob("*.md"))]:
        assert "not on any phone yet" not in doc.read_text(), doc.name


def test_the_guides_name_what_leaves_or_stays():
    # Six statements that misled people until 0.7.3: each guide must name the exception or the missing item.
    read = lambda name: (HERE / name).read_text()
    for doc in ("docs/FAQ.md", "SECURITY.md", "docs/PRIVACY.md"):
        assert "all your days" in read(doc).lower(), doc
    assert "the file with all your days" in read("docs/BUILD-FAQ.md")
    assert "The copies Your backups makes include the tags, check-ins and experiments" in read("docs/BUILD-FAQ.md")
    assert "heart rate interval, SpO2 and daytime stress" in read("docs/PRIVACY.md")
    assert "In the app only one date stays" in read("README.md") and "Only one date without readings stays" in read("docs/PROMISES.md")
    for doc in ("docs/PRIVACY.md", "docs/PROMISES.md"):
        assert "the widget may still show" in read(doc), doc



def test_the_report_page_shares_plain_data_without_the_name():
    # Share plain data writes DataExport's two files for the days shown, never with the typed name.
    page = _code(APP / "DoctorReportPage.swift")
    make = _body(page, "func makeDataFiles()")
    assert "DoctorReportFiles.writeData(shown, into: dir)" in make and "name" not in make
    write = _body(page, "static func writeData(_ report: DoctorReport, into dir: URL) throws -> [URL]")
    assert "DataExport.json(report)" in write and "DataExport.csv(report)" in write
    assert "TempExport.write(into: dir" in write and "FileProtectionType.complete" in write
    assert ".completeFileProtection]" in write


def test_share_files_of_a_closed_page_are_removed_and_never_shown():
    # Codex's review of #66: each request writes in its own folder (TempExport.write removes it on any failure);
    # closing the page ends the request, and a request that is no longer current removes only its own folder.
    page = _code(APP / "DoctorReportPage.swift")
    for name in ("func makeFiles()", "func makeDataFiles()"):
        make = _body(page, name)
        assert "let id = ticket.start()" in make and "show(urls, id: id, dir: dir)" in make
        assert "files =" not in make
    show = _body(page, "private func show(_ urls: [URL]?, id: UUID, dir: URL)")
    assert show.index("guard ticket.isCurrent(id)") < show.index("DoctorReportFiles.remove(dir)") < show.index("files = urls")
    assert "removeAll" not in show
    assert "ticket.invalidate()" in _body(page, "func cancel()")
    # A new window (30, 60 or 90 days) ends a request still writing too (Antigravity's note).
    assert "ticket.invalidate()" in _body(page, "func load(store: PhoneRingStore?)")
    ended = _body(page, "func sharingEnded()")
    assert "removeAll" not in ended and "DoctorReportFiles.remove(dir)" in ended
    assert "TempExport.write(into: dir" in _body(page, "static func write(_ report: DoctorReport, into dir: URL) throws -> [URL]")
def test_the_early_warning_notice_is_off_by_default_and_shows_no_numbers():
    # #109 follow-up: the switch reads a Bool key (false until turned on); the notice is posted after a read of the
    # phone's data only through DriftNotice.shouldNotify, with DriftNotice's fixed words and no numbers.
    model = _code(APP / "RingSyncModel.swift")
    assert "driftNoticeOn = defaults.bool(forKey: Key.driftNotice)" in model
    post = _body(model, "private func postDriftNoticeIfDue(_ snap: PhoneRingStore.Snapshot)")
    assert "guard !isDemo" in post and "DriftNotice.shouldNotify(on: driftNoticeOn" in post
    assert "content.body = DriftNotice.body" in post and "snap.drift?.nights" in post
    assert "drift?.signals" not in post and "headline" not in post
    # One at a time, and the day is saved only after iOS took the notice (Codex's review).
    assert post.index("driftSending.begin(day: day)") < post.index("try await center.add(request)")
    assert post.index("notificationSettings().authorizationStatus") < post.index("try await center.add(request)") < post.index(
        "defaults.set(sent, forKey: Key.driftNotified)")
    assert "if driftNoticeOn, status == .authorized || status == .provisional" in post
    assert post.count("defaults.set(") == 1 and "driftSending.finish(added: added)" in post
    refresh = _body(model, "func refreshPhoneSummary() async")
    assert refresh.index("postDriftNoticeIfDue(snap)") < refresh.index("lastPhoneSnapshot = snap")
    settings = _code(APP / "SettingsPage.swift")
    assert "Toggle(DriftNotice.switchLabel" in settings and "DriftNotice.footer" in settings
# ---------------------------------------------------------------- privacy manifests, temporary copies, capped reads

APP_PRIVACY = APP / "PrivacyInfo.xcprivacy"
WIDGET_PRIVACY = WIDGET_DIR / "PrivacyInfo.xcprivacy"
NO_TRACKING = {"NSPrivacyTracking": False, "NSPrivacyTrackingDomains": [], "NSPrivacyCollectedDataTypes": []}


def test_app_and_widget_each_have_a_privacy_manifest():
    # Each target's folder is a synchronized folder of that target only, so the file in it is in that target's
    # bundle; the app's folder has no exception that leaves it out.
    text = PBXPROJ.read_text()
    groups = {re.search(r"\bpath = (\w+);", body).group(1): gid
              for gid, body in _objects(text, "PBXFileSystemSynchronizedRootGroup").items()}
    for target, folder in (("RingDiary", "RingDiary"), ("RingWidget", "RingWidget")):
        synced = re.search(r"fileSystemSynchronizedGroups = \((.*?)\);", _target(text, target), re.S).group(1)
        assert groups[folder] in synced, target
    assert "PrivacyInfo" not in text
    # The app keeps its own settings in UserDefaults (reason CA92.1: read and written by this app only), and reads
    # file dates and sizes (C617.1: files in its own container, such as its build's date and its database;
    # 3B52.1: the backups folder the person picked). It tracks nothing, collects nothing and has no tracking
    # domains (Antigravity's App Store note on PR 61, ITMS-91053).
    assert plistlib.loads(APP_PRIVACY.read_bytes()) == {**NO_TRACKING, "NSPrivacyAccessedAPITypes": [
        {"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryUserDefaults",
         "NSPrivacyAccessedAPITypeReasons": ["CA92.1"]},
        {"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryFileTimestamp",
         "NSPrivacyAccessedAPITypeReasons": ["C617.1", "3B52.1"]}]}
    # The widget reads only the keychain entry: no API that needs a reason (its code never names UserDefaults).
    assert plistlib.loads(WIDGET_PRIVACY.read_bytes()) == {**NO_TRACKING, "NSPrivacyAccessedAPITypes": []}
    for path in _widget_swift():
        assert "UserDefaults" not in _code(path), path.name
    assert sorted((HERE / "ios").rglob("PrivacyInfo.xcprivacy")) == sorted([APP_PRIVACY, WIDGET_PRIVACY])


def test_leftover_temporary_copies_are_removed_only_by_name():
    # The only removal is of names TempCopies.leftovers picks (a prefix and a whole random id), directly in the
    # app's temporary folder: at launch (every kind, and a restore's copies, D5) and before a new copy of the
    # same kind is made. At launch the report's share folder goes too (each share removes only its own).
    code = _code(APP / "TempCopiesOnDisk.swift")
    assert code.count("removeItem(") == 1
    assert "TempCopies.leftovers(in: names, prefixes: prefixes)" in code
    assert "allPrefixes = [PhoneBackupFiles.snapshotFolderPrefix, MacBackupCopy.folderPrefix]" in code
    assert "+ TempCopies.restorePrefixes\n" in code
    launch = _body(code, "static func removeAtLaunch()")
    assert "DoctorReportFiles.removeAll()" in launch
    # A list of experiments that a save was stopped with goes at launch too, before anything can save a new one.
    assert "if let list = try? ExperimentStore.url() { ExperimentFile.removeStaged(beside: list) }" in launch
    page = _code(APP / "DoctorReportPage.swift")
    assert page.count("DoctorReportFiles.removeAll()") == 0
    model = _code(APP / "PhoneBackupModel.swift")
    assert _body(model, "init()").count("TempCopiesOnDisk.removeAtLaunch()") == 1
    backup = _function(model, "save")
    assert (backup.index("removeLeftovers(prefixes: [PhoneBackupFiles.snapshotFolderPrefix])")
            < backup.index("store.writeBackup(day: day, entries: try BackupEntries.files(in: folder))"))
    mac = _code(APP / "MacBackupCopy.swift")
    assert 'static let folderPrefix = "mac-import-"' in mac
    assert mac.index("removeLeftovers(prefixes: [folderPrefix])") < mac.index("folderPrefix + UUID().uuidString")
    calls = [p.name for p in sorted(APP.glob("*.swift")) if "removeLeftovers(" in _code(p)]
    assert calls == ["MacBackupCopy.swift", "PhoneBackupModel.swift", "TempCopiesOnDisk.swift"]
    assert 'PhoneBackupFiles.snapshotFolderPrefix + UUID().uuidString' in _code(APP / "PhoneRingStore.swift")


def test_small_files_are_read_with_a_size_limit():
    # The backups folder's marker goes through CappedRead (1 MB).
    summary = _code(APP / "SummaryModel.swift")
    # The one whole read left is the app's own provisioning profile, inside its bundle.
    assert summary.count("Data(contentsOf:") == 1 and 'withExtension: "mobileprovision"' in summary
    assert "Data(contentsOf:" not in _code(APP / "PhoneBackupFiles.swift")
    assert "CappedRead.read(url)" in _function(_code(APP / "PhoneBackupFiles.swift"), "readMarker")
    assert "defaults.set(data" not in summary


def test_ring_folder_is_made_in_one_place_for_these_files():
    # Application Support/Ring and its protection come from RingFolder alone, so its gate (`DataGate`, shut while
    # everything is deleted) stops every file the app keeps, ring.db included.
    folder = _code(APP / "RingFolder.swift")
    assert ".applicationSupportDirectory" in folder and 'appendingPathComponent("Ring", isDirectory: true)' in folder
    assert "attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]" in folder
    made = folder[folder.index("static func url() throws"):]
    assert made.index("try DataGate.shared.check()") < made.index("createDirectory(")
    users = {"HealthExportRunner.swift", "PhoneRingStore.swift",
             "DashboardModel.swift", "DashboardCards.swift", "TodayView.swift", "ExperimentsCard.swift"}
    for path in APP.rglob("*.swift"):
        code = _code(path)
        if path.name in users:
            assert "RingFolder.file(" in code or "RingFolder.url()" in code, path.name
        if path.name != "RingFolder.swift":
            assert "applicationSupportDirectory" not in code and 'Component("Ring"' not in code, path.name


def test_last_night_says_when_its_stages_could_not_be_read():
    # #22: a night of only unknown stage codes shows SleepStagesState's line in place of the chart, a night
    # with some unknown minutes adds the line under the stage totals, and the chart draws only readable spans.
    cards = _code(APP / "DashboardCards.swift")
    assert "case .unreadable = SleepStagesState.of(totals: night.totals)" in cards
    assert cards.count("SleepStagesState.of(totals: night.totals).line") == 2
    assert "ForEach(Self.drawnSpans(night.spans))" in cards and "ForEach(night.spans)" not in cards
    assert "SleepStagesState.connectors(spans.map(\\.stage))" in cards


def test_sync_triggers_wire_from_app_entry_points_into_sync_options_without_timezone_offset():
    model = _code(APP / "RingSyncModel.swift")
    store = _code(APP / "PhoneRingStore.swift")

    # Neither RingSyncModel.runSync nor PhoneRingStore.sync may silently default to .unknown.
    assert "trigger: SyncTrigger)" in model and "trigger: SyncTrigger = .unknown" not in model
    assert "trigger: SyncTrigger," in store and "trigger: SyncTrigger = .unknown" not in store

    # Manual entry points: Sync now / pull-to-refresh, Apply settings to ring, and deferred Sync now.
    assert "runSync(userActive: true, trigger: .manual)" in _body(model, "func syncNow()")
    assert "runSync(userActive: true, profile: desiredLoggingProfile, trigger: .manual)" in _body(
        model, "func turnOnLogging()"
    )
    assert "runSync(userActive: true, trigger: .manual)" in _body(model, "private func endExclusiveUse()")

    # Foreground / app-open entry points.
    assert "private func syncAsOnOpening(trigger: SyncTrigger = .appOpen)" in model
    assert "syncAsOnOpening()" in _body(model, "func appBecameActive()")
    assert "syncAsOnOpening(trigger: .automatic)" in _body(model, "private func endExclusiveUse()")
    opening = _body(model, "private func syncAsOnOpening(")
    assert "case .sync: runSync(userActive: true, onOpening: true, trigger: trigger)" in opening
    assert "case .stepsOnly: runSync(stepsOnly: true, trigger: trigger)" in opening
    assert "backgroundRefreshArmed = false" in _body(model, "func appBecameActive()")

    # Background app-refresh & pending-connect entry points.
    assert "backgroundRefreshArmed = true" in _body(model, "func backgroundRefresh() async")
    helper = _body(model, "static func pendingConnectTrigger(")
    assert "backgroundRefreshArmed && applicationState != .active" in helper   # opened meanwhile: not in the background
    assert "refreshed || applicationState == .background ? .background : .automatic" in helper
    came_in = _body(model, "func ringCameIntoRange()")
    assert "Self.pendingConnectTrigger(" in came_in and "runSync(trigger: trigger)" in came_in

    # PhoneRingStore forwards trigger into both SyncOptions paths and stores no timezone offset.
    run_sync = _body(model, "private func runSync(")
    assert "trigger: trigger)" in run_sync
    store_sync = _body(store, "func sync(link: any RingLink")
    assert "SyncOptions.stepsOnly(yesterday: yesterday, trigger: trigger)" in store_sync
    assert "trigger: trigger)" in store_sync
    assert "tzOffsetMinutes" not in store_sync and "secondsFromGMT" not in store_sync
