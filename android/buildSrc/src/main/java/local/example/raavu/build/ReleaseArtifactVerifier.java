package local.example.raavu.build;

import org.w3c.dom.Document;
import org.w3c.dom.Element;
import org.w3c.dom.Node;
import org.w3c.dom.NodeList;

import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.nio.file.FileVisitResult;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.SimpleFileVisitor;
import java.nio.file.attribute.BasicFileAttributes;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Deque;
import java.util.Enumeration;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.TreeSet;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import javax.xml.parsers.DocumentBuilderFactory;

/**
 * Verifies the actual shipped Release artifacts:
 * - Packaged APK manifest and every packaged variant of the referenced backup rule XML files,
 *   read directly from the finished APK with the pinned build-tools `aapt2`.
 * - No shadow backup rule XML files in any source folder outside `src/main`.
 * - Stripped Release `libRaavuEngineJNI.so` dynamic `Java_*` exports via pinned NDK `llvm-nm`.
 * - R8-minified DEX class descriptors and string table in every shipped `classes*.dex`.
 *
 * Known limits (documented for Part 1): inspects DEX class/string names against forbidden tokens
 * and checks dynamic exports of `libRaavuEngineJNI.so` (not other native libraries or assets).
 */
public final class ReleaseArtifactVerifier {
    public static final String ANDROID_NS = "http://schemas.android.com/apk/res/android";
    public static final String TOOLS_NS = "http://schemas.android.com/tools";
    public static final String REMOVED_ANDROIDX_RECEIVER_PERMISSION =
        "${applicationId}.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION";

    // Explicit permission allowlist: Android 12+ Bluetooth scan + connect and normal USE_BIOMETRIC
    // for platform BiometricPrompt screen-lock confirmation on Restore and Delete all my data.
    // Never INTERNET, location, storage, or deprecated USE_FINGERPRINT.
    public static final String PERMISSION_BLUETOOTH_SCAN = "android.permission.BLUETOOTH_SCAN";
    public static final String PERMISSION_BLUETOOTH_CONNECT = "android.permission.BLUETOOTH_CONNECT";
    public static final String PERMISSION_USE_BIOMETRIC = "android.permission.USE_BIOMETRIC";
    public static final Set<String> ALLOWED_PERMISSIONS = Set.of(
        PERMISSION_BLUETOOTH_SCAN,
        PERMISSION_BLUETOOTH_CONNECT,
        PERMISSION_USE_BIOMETRIC
    );

    // Required domains that must be fully excluded in backup_rules.xml and data_extraction_rules.xml.
    public static final Set<String> REQUIRED_EXCLUDED_DOMAINS = Set.of(
        "root", "file", "database", "sharedpref", "external"
    );

    // Baseline backup rule XML names that may live only under src/main.
    public static final Set<String> BASELINE_BACKUP_RULE_FILENAMES = Set.of(
        "backup_rules.xml",
        "data_extraction_rules.xml"
    );

    // Exact 30 JNI exports permitted in Release libRaavuEngineJNI.so.
    public static final Set<String> ALLOWED_RELEASE_JNI_EXPORTS = Set.of(
        "Java_local_example_raavu_engine_NativeEngine_nativeEngineInfo",
        "Java_local_example_raavu_engine_NativeEngine_nativeDayScores",
        "Java_local_example_raavu_engine_NativeEngine_nativeTodayPage",
        "Java_local_example_raavu_engine_NativeEngine_nativeToggleCardFold",
        "Java_local_example_raavu_engine_NativeEngine_nativeTrendsPage",
        "Java_local_example_raavu_engine_NativeEngine_nativeMarkWeekSeen",
        "Java_local_example_raavu_engine_NativeEngine_nativeRingBattery",
        "Java_local_example_raavu_engine_NativeEngine_nativeSettingsSnapshot",
        "Java_local_example_raavu_engine_NativeEngine_nativeUpdateSettings",
        "Java_local_example_raavu_engine_NativeEngine_nativeSleepTimeChoices",
        "Java_local_example_raavu_engine_NativeEngine_nativeCorrectSleepTimes",
        "Java_local_example_raavu_engine_NativeEngine_nativeSetLoggingPreferences",
        "Java_local_example_raavu_engine_NativeEngine_nativeTurnOnLogging",
        "Java_local_example_raavu_engine_NativeEngine_nativeConfigureSync",
        "Java_local_example_raavu_engine_NativeEngine_nativeSyncStatus",
        "Java_local_example_raavu_engine_NativeEngine_nativeStartSearch",
        "Java_local_example_raavu_engine_NativeEngine_nativeChooseRing",
        "Java_local_example_raavu_engine_NativeEngine_nativeCancelChoosing",
        "Java_local_example_raavu_engine_NativeEngine_nativeStartSync",
        "Java_local_example_raavu_engine_NativeEngine_nativeCancelSync",
        "Java_local_example_raavu_engine_NativeEngine_nativeForgetRing",
        "Java_local_example_raavu_engine_NativeEngine_nativeOnRadioEvent",
        "Java_local_example_raavu_engine_NativeEngine_nativeOnRadioPacket",
        "Java_local_example_raavu_engine_NativeEngine_nativeCheckBackupFolder",
        "Java_local_example_raavu_engine_NativeEngine_nativeStopBackups",
        "Java_local_example_raavu_engine_NativeEngine_nativeRunBackup",
        "Java_local_example_raavu_engine_NativeEngine_nativeInspectBackupFile",
        "Java_local_example_raavu_engine_NativeEngine_nativeRestoreBackup",
        "Java_local_example_raavu_engine_NativeEngine_nativeDeleteAllStatus",
        "Java_local_example_raavu_engine_NativeEngine_nativeDeleteAllAction"
    );

    // Debug-only symbols/classes/strings that must never ship in Release .so exports or .dex.
    public static final List<String> FORBIDDEN_DEBUG_TOKENS = List.of(
        "DebugNativeEngine",
        "DebugDeleteStepHook",
        "ProcessRestartProbeService",
        "nativeSeedSampleDatabase",
        "nativeProbeRuntime",
        "nativeSetPretendRingMode",
        "nativeResetPretendRing",
        "nativeSetDeleteAllStepHook",
        "PretendRingLink",
        "FakeRing",
        "pretend-ring",
        "SampleDatabase",
        "ConcurrencyProbeActor",
        "sample-raavu-part1.db",
        "raavu.android.probe"
    );

    // UTF-8 marker strings that live exclusively in pretend-ring / debug-only native code
    // (.rodata survives llvm-strip even when no debug symbols are exported).
    public static final List<String> FORBIDDEN_NATIVE_STRINGS = List.of(
        "R09 pretend (works)",
        "R09 pretend (can't connect)",
        "R09 pretend (stops once)",
        "pretend-ring.stopped",
        "pretend-ring.settings-changed",
        "raavu-debug-pretend-ring-binding",
        "PretendRingLink",
        "FakeRing",
        "SampleDatabase",
        "ConcurrencyProbeActor",
        "sample-raavu-part1.db",
        "raavu.android.probe"
    );

    private static final Pattern XMLTREE_ELEMENT = Pattern.compile("^E:\\s+(\\S+)(?:\\s+\\(line=\\d+\\))?$");
    private static final Pattern XMLTREE_ATTR_KEY_ID = Pattern.compile("\\(0x[0-9a-fA-F]+\\)$");
    private static final Pattern RES_DECLARATION = Pattern.compile("^resource\\s+(0x[0-9a-fA-F]+)\\s+(\\S+)(?:\\s+.*)?$");
    private static final Pattern RES_CONFIG_LINE = Pattern.compile("^\\(([^)]*)\\)\\s+(.*)$");
    private static final Pattern RES_FILE_XML = Pattern.compile("^\\(file\\)\\s+(\\S+)\\s+type=XML$");
    private static final Pattern RES_ALIAS = Pattern.compile("^@(0x[0-9a-fA-F]+)$");

    private ReleaseArtifactVerifier() {}

    /**
     * Checks the merged Release XML manifest and the source XML files it references.
     * Enforces strict `android:debuggable` (must be absent or explicitly `"false"`).
     * Returns the resolved XML filenames referenced by `dataExtractionRules` and `fullBackupContent`.
     */
    public static Set<String> verifyManifestAndBackupRules(File mergedManifest, File resXmlDir) {
        if (mergedManifest == null || !mergedManifest.isFile()) {
            throw new IllegalStateException("Merged release manifest not found at " + mergedManifest);
        }
        Document doc = parseXml(mergedManifest, true);

        List<String> unexpectedPermissions = new ArrayList<>();
        for (String tag : List.of("uses-permission", "uses-permission-sdk-23")) {
            NodeList permissions = doc.getElementsByTagName(tag);
            for (int i = 0; i < permissions.getLength(); i++) {
                Node item = permissions.item(i);
                Node attr = item.getAttributes() != null
                    ? item.getAttributes().getNamedItemNS(ANDROID_NS, "name")
                    : null;
                String perm = attr != null ? attr.getNodeValue() : "<unnamed>";
                Node toolsNodeAttr = item.getAttributes() != null
                    ? item.getAttributes().getNamedItemNS(TOOLS_NS, "node")
                    : null;
                if (REMOVED_ANDROIDX_RECEIVER_PERMISSION.equals(perm)
                    && toolsNodeAttr != null
                    && "remove".equals(toolsNodeAttr.getNodeValue())) {
                    // Explicit source-manifest removal directive for AndroidX Core's synthetic
                    // API < 33 broadcast permission; absent in the merged Release manifest.
                    continue;
                }
                if (!ALLOWED_PERMISSIONS.contains(perm)) {
                    unexpectedPermissions.add(perm);
                } else if (PERMISSION_BLUETOOTH_SCAN.equals(perm)) {
                    String flags = getAndroidAttr(item, "usesPermissionFlags");
                    if (!isNeverForLocationFlags(flags)) {
                        throw new IllegalStateException(
                            "Merged release manifest BLUETOOTH_SCAN must set android:usesPermissionFlags=\"neverForLocation\" (was: " + flags + ")"
                        );
                    }
                }
            }
        }
        if (!unexpectedPermissions.isEmpty()) {
            throw new IllegalStateException(
                "Unexpected permission(s) in merged release manifest (allowed: "
                    + ALLOWED_PERMISSIONS + "): " + unexpectedPermissions
            );
        }

        Node appNode = doc.getElementsByTagName("application").item(0);
        if (appNode == null) {
            throw new IllegalStateException("No <application> element in merged release manifest");
        }
        String allowBackup = getAndroidAttr(appNode, "allowBackup");
        if (!isExplicitFalse(allowBackup)) {
            throw new IllegalStateException(
                "Merged release manifest must set android:allowBackup=\"false\" (was: " + allowBackup + ")"
            );
        }
        String debuggable = getAndroidAttr(appNode, "debuggable");
        if (debuggable != null && !isExplicitFalse(debuggable)) {
            throw new IllegalStateException(
                "Merged release manifest must omit android:debuggable or set it to \"false\" (was: " + debuggable + ")"
            );
        }

        String dataExtractionRef = getAndroidAttr(appNode, "dataExtractionRules");
        String fullBackupRef = getAndroidAttr(appNode, "fullBackupContent");
        File dataExtractionXml = resolveXmlResource(dataExtractionRef, resXmlDir, "android:dataExtractionRules");
        File fullBackupXml = resolveXmlResource(fullBackupRef, resXmlDir, "android:fullBackupContent");

        verifyDataExtractionRulesXml(dataExtractionXml);
        verifyFullBackupContentXml(fullBackupXml);

        Set<String> names = new LinkedHashSet<>();
        names.add(dataExtractionXml.getName());
        names.add(fullBackupXml.getName());
        return names;
    }

    /**
     * Stops the Release check if any source directory under `app/src` other than `src/main`
     * contains a file (or symlink) matching any of the backup rule XML filenames.
     */
    public static void verifyNoShadowBackupRulesOutsideMain(File appSrcDir, Set<String> backupRuleFileNames) {
        if (appSrcDir == null || !appSrcDir.isDirectory()) {
            throw new IllegalStateException("Android app source directory not found at " + appSrcDir);
        }
        Set<String> watchedNames = new HashSet<>(BASELINE_BACKUP_RULE_FILENAMES);
        if (backupRuleFileNames != null) {
            watchedNames.addAll(backupRuleFileNames);
        }
        File[] sourceSetDirs = appSrcDir.listFiles(File::isDirectory);
        if (sourceSetDirs == null) {
            return;
        }
        List<String> shadows = new ArrayList<>();
        for (File sourceSet : sourceSetDirs) {
            if ("main".equals(sourceSet.getName())) {
                continue;
            }
            Path rootPath = appSrcDir.toPath();
            try {
                Files.walkFileTree(sourceSet.toPath(), new SimpleFileVisitor<Path>() {
                    @Override
                    public FileVisitResult visitFile(Path file, BasicFileAttributes attrs) {
                        Path fileName = file.getFileName();
                        if (fileName != null && watchedNames.contains(fileName.toString())) {
                            shadows.add(rootPath.relativize(file).toString());
                        }
                        return FileVisitResult.CONTINUE;
                    }
                });
            } catch (Exception e) {
                throw new IllegalStateException(
                    "Failed to scan source set " + sourceSet + " for shadow backup rules: " + e.getMessage(), e
                );
            }
        }
        if (!shadows.isEmpty()) {
            shadows.sort(String::compareTo);
            throw new IllegalStateException(
                "Backup rules file(s) found outside src/main (disallowed override/shadow): " + shadows
            );
        }
    }

    /**
     * Reads `AndroidManifest.xml`, the resource table, and every packaged variant of the
     * `dataExtractionRules` and `fullBackupContent` XML files directly from the finished APK
     * using the pinned build-tools `aapt2`.
     */
    public static Set<String> verifyPackagedApkManifestAndBackupRules(
        File apkFile,
        File aapt2Exe,
        File appSrcDir
    ) {
        if (apkFile == null || !apkFile.isFile()) {
            throw new IllegalStateException("Release APK not found at " + apkFile);
        }
        if (aapt2Exe == null || !aapt2Exe.canExecute()) {
            throw new IllegalStateException("aapt2 executable not found at " + aapt2Exe);
        }

        List<String> manifestLines = runCommand(List.of(
            aapt2Exe.getAbsolutePath(), "dump", "xmltree", "--file", "AndroidManifest.xml", apkFile.getAbsolutePath()
        ));
        XmlTreeNode manifestRoot = parseAapt2XmlTree(manifestLines, apkFile.getName() + ":AndroidManifest.xml");
        if (!"manifest".equals(manifestRoot.tag)) {
            throw new IllegalStateException(
                "Expected <manifest> root in packaged " + apkFile.getName() + ", found <" + manifestRoot.tag + ">"
            );
        }

        List<String> unexpectedPermissions = new ArrayList<>();
        for (XmlTreeNode node : manifestRoot.allDescendants()) {
            if ("uses-permission".equals(node.tag) || "uses-permission-sdk-23".equals(node.tag)) {
                String perm = node.androidAttr("name");
                if (perm == null) {
                    perm = "<unnamed>";
                }
                if (!ALLOWED_PERMISSIONS.contains(perm)) {
                    unexpectedPermissions.add(perm);
                } else if (PERMISSION_BLUETOOTH_SCAN.equals(perm)) {
                    String flags = node.androidAttr("usesPermissionFlags");
                    if (!isNeverForLocationFlags(flags)) {
                        throw new IllegalStateException(
                            "Packaged APK " + apkFile.getName()
                                + " BLUETOOTH_SCAN must set android:usesPermissionFlags=\"neverForLocation\" (was: " + flags + ")"
                        );
                    }
                }
            }
        }
        if (!unexpectedPermissions.isEmpty()) {
            throw new IllegalStateException(
                "Unexpected permission(s) in packaged APK " + apkFile.getName()
                    + " (allowed: " + ALLOWED_PERMISSIONS + "): " + unexpectedPermissions
            );
        }

        List<XmlTreeNode> apps = manifestRoot.directChildren("application");
        if (apps.size() != 1) {
            throw new IllegalStateException(
                "Expected exactly one <application> in packaged APK " + apkFile.getName() + ", found " + apps.size()
            );
        }
        XmlTreeNode app = apps.get(0);

        String allowBackup = app.androidAttr("allowBackup");
        if (!isExplicitFalse(allowBackup)) {
            throw new IllegalStateException(
                "Packaged APK " + apkFile.getName()
                    + " must set android:allowBackup=\"false\" (was: " + allowBackup + ")"
            );
        }

        String debuggable = app.androidAttr("debuggable");
        if (debuggable != null && !isExplicitFalse(debuggable)) {
            throw new IllegalStateException(
                "Packaged APK " + apkFile.getName()
                    + " must omit android:debuggable or set it to \"false\" (was: " + debuggable + ")"
            );
        }

        String dataExtractionRef = app.androidAttr("dataExtractionRules");
        String fullBackupRef = app.androidAttr("fullBackupContent");
        String dataExtractionId = parseResourceRefId(dataExtractionRef, "android:dataExtractionRules", apkFile.getName());
        String fullBackupId = parseResourceRefId(fullBackupRef, "android:fullBackupContent", apkFile.getName());

        List<String> resourceLines = runCommand(List.of(
            aapt2Exe.getAbsolutePath(), "dump", "resources", apkFile.getAbsolutePath()
        ));
        Map<String, Aapt2Resource> resourceTable = parseAapt2Resources(resourceLines);

        ResolvedXmlResource dataExtraction = resolvePackagedXmlResource(
            dataExtractionId, resourceTable, "android:dataExtractionRules", apkFile.getName()
        );
        ResolvedXmlResource fullBackup = resolvePackagedXmlResource(
            fullBackupId, resourceTable, "android:fullBackupContent", apkFile.getName()
        );

        Set<String> ruleFileNames = new LinkedHashSet<>();
        ruleFileNames.add(dataExtraction.canonicalFileName);
        ruleFileNames.add(fullBackup.canonicalFileName);

        if (appSrcDir != null) {
            verifyNoShadowBackupRulesOutsideMain(appSrcDir, ruleFileNames);
        }

        for (PackagedXmlVariant variant : dataExtraction.variants) {
            List<String> xmlLines = runCommand(List.of(
                aapt2Exe.getAbsolutePath(), "dump", "xmltree", "--file", variant.apkPath, apkFile.getAbsolutePath()
            ));
            String label = apkFile.getName() + ":" + variant.apkPath + " (" + variant.config + ")";
            XmlTreeNode root = parseAapt2XmlTree(xmlLines, label);
            verifyDataExtractionRulesTree(root, label);
        }

        for (PackagedXmlVariant variant : fullBackup.variants) {
            List<String> xmlLines = runCommand(List.of(
                aapt2Exe.getAbsolutePath(), "dump", "xmltree", "--file", variant.apkPath, apkFile.getAbsolutePath()
            ));
            String label = apkFile.getName() + ":" + variant.apkPath + " (" + variant.config + ")";
            XmlTreeNode root = parseAapt2XmlTree(xmlLines, label);
            verifyFullBackupContentTree(root, label);
        }

        return ruleFileNames;
    }

    /**
     * Full Release APK verification: packaged manifest + every packaged backup rule variant via
     * pinned `aapt2`, shadow source-set check outside `src/main`, exact Release JNI exports via
     * pinned `llvm-nm`, and zero forbidden debug classes/strings in shipped DEX files.
     */
    public static void verifyShippedApk(
        File apkFile,
        File aapt2Exe,
        File llvmNmExe,
        File appSrcDir
    ) {
        verifyPackagedApkManifestAndBackupRules(apkFile, aapt2Exe, appSrcDir);
        verifyArchiveCodeAndNativeLibs(apkFile, "lib/", "", llvmNmExe);
    }

    /**
     * Full Release AAB verification (run in Gradle with `dependsOn(verifyReleaseApkArtifacts)`):
     * merged manifest + backup rules, shadow source-set check outside `src/main`, presence of
     * packaged `base/res/xml/...` rule entries inside the bundle, exact Release JNI exports via
     * pinned `llvm-nm`, and zero forbidden debug classes/strings in shipped `base/dex/*.dex`.
     */
    public static void verifyShippedBundle(
        File aabFile,
        File llvmNmExe,
        File mergedManifest,
        File appSrcDir
    ) {
        if (aabFile == null || !aabFile.isFile()) {
            throw new IllegalStateException("Release AAB not found at " + aabFile);
        }
        if (appSrcDir == null || !appSrcDir.isDirectory()) {
            throw new IllegalStateException("Android app source directory not found at " + appSrcDir);
        }
        Set<String> ruleFileNames = verifyManifestAndBackupRules(mergedManifest, new File(appSrcDir, "main/res/xml"));
        verifyNoShadowBackupRulesOutsideMain(appSrcDir, ruleFileNames);

        try (ZipFile zip = new ZipFile(aabFile)) {
            for (String ruleFile : ruleFileNames) {
                String expectedEntry = "base/res/xml/" + ruleFile;
                if (zip.getEntry(expectedEntry) == null) {
                    throw new IllegalStateException(
                        "Release AAB " + aabFile.getName() + " is missing expected packaged rule entry: " + expectedEntry
                    );
                }
            }
            // Also reject any qualified backup-rule variants (e.g. base/res/xml-v31/backup_rules.xml) in the bundle.
            List<String> unexpectedVariants = new ArrayList<>();
            Enumeration<? extends ZipEntry> entries = zip.entries();
            while (entries.hasMoreElements()) {
                String name = entries.nextElement().getName();
                if (name.startsWith("base/res/xml-")) {
                    int slash = name.lastIndexOf('/');
                    String fileName = slash >= 0 ? name.substring(slash + 1) : name;
                    if (ruleFileNames.contains(fileName) || BASELINE_BACKUP_RULE_FILENAMES.contains(fileName)) {
                        unexpectedVariants.add(name);
                    }
                }
            }
            if (!unexpectedVariants.isEmpty()) {
                unexpectedVariants.sort(String::compareTo);
                throw new IllegalStateException(
                    "Release AAB " + aabFile.getName()
                        + " contains unexpected qualified backup rule variant(s): " + unexpectedVariants
                );
            }
        } catch (IllegalStateException e) {
            throw e;
        } catch (Exception e) {
            throw new IllegalStateException(
                "Failed to inspect Release AAB " + aabFile.getName() + ": " + e.getMessage(), e
            );
        }

        verifyArchiveCodeAndNativeLibs(aabFile, "base/lib/", "base/dex/", llvmNmExe);
    }

    public static void verifyDataExtractionRulesXml(File xmlFile) {
        Document doc = parseXml(xmlFile, false);
        for (String section : List.of("cloud-backup", "device-transfer")) {
            NodeList nodes = doc.getElementsByTagName(section);
            if (nodes.getLength() != 1) {
                throw new IllegalStateException(
                    xmlFile.getName() + " must declare exactly one <" + section + "> element"
                );
            }
            verifyExcludeAllSection((Element) nodes.item(0), xmlFile.getName() + " <" + section + ">");
        }
    }

    public static void verifyFullBackupContentXml(File xmlFile) {
        Document doc = parseXml(xmlFile, false);
        NodeList nodes = doc.getElementsByTagName("full-backup-content");
        if (nodes.getLength() != 1) {
            throw new IllegalStateException(
                xmlFile.getName() + " must declare exactly one <full-backup-content> element"
            );
        }
        verifyExcludeAllSection((Element) nodes.item(0), xmlFile.getName() + " <full-backup-content>");
    }

    private static void verifyDataExtractionRulesTree(XmlTreeNode root, String label) {
        if (!"data-extraction-rules".equals(root.tag)) {
            throw new IllegalStateException(
                label + " must have <data-extraction-rules> root (found <" + root.tag + ">)"
            );
        }
        for (String section : List.of("cloud-backup", "device-transfer")) {
            List<XmlTreeNode> nodes = root.directChildren(section);
            if (nodes.size() != 1) {
                throw new IllegalStateException(
                    label + " must declare exactly one <" + section + "> element (found " + nodes.size() + ")"
                );
            }
            verifyExcludeAllTreeSection(nodes.get(0), label + " <" + section + ">");
        }
    }

    private static void verifyFullBackupContentTree(XmlTreeNode root, String label) {
        if (!"full-backup-content".equals(root.tag)) {
            throw new IllegalStateException(
                label + " must have <full-backup-content> root (found <" + root.tag + ">)"
            );
        }
        verifyExcludeAllTreeSection(root, label + " <full-backup-content>");
    }

    private static void verifyExcludeAllTreeSection(XmlTreeNode section, String label) {
        Set<String> fullExcludes = new HashSet<>();
        for (XmlTreeNode child : section.children) {
            if ("include".equals(child.tag)) {
                throw new IllegalStateException(label + " must not contain any <include> rule");
            }
            if ("exclude".equals(child.tag)) {
                String domain = child.attr("domain");
                domain = domain != null ? domain : "";
                String path = child.attr("path");
                path = path != null ? path : "";
                if (!path.isEmpty() && !".".equals(path)) {
                    throw new IllegalStateException(
                        label + " narrowed <exclude domain=\"" + domain + "\" path=\"" + path
                            + "\"> instead of excluding the entire domain (path=\".\")"
                    );
                }
                fullExcludes.add(domain);
            }
        }
        Set<String> missing = new TreeSet<>(REQUIRED_EXCLUDED_DOMAINS);
        missing.removeAll(fullExcludes);
        if (!missing.isEmpty()) {
            throw new IllegalStateException(
                label + " does not exclude all required domains; missing: " + missing
            );
        }
    }

    private static void verifyExcludeAllSection(Element section, String label) {
        Set<String> fullExcludes = new HashSet<>();
        NodeList children = section.getChildNodes();
        for (int i = 0; i < children.getLength(); i++) {
            Node child = children.item(i);
            if (child.getNodeType() != Node.ELEMENT_NODE) {
                continue;
            }
            Element elem = (Element) child;
            String tag = elem.getTagName();
            if ("include".equals(tag)) {
                throw new IllegalStateException(label + " must not contain any <include> rule");
            }
            if ("exclude".equals(tag)) {
                String domain = elem.getAttribute("domain");
                String path = elem.hasAttribute("path") ? elem.getAttribute("path") : "";
                if (!path.isEmpty() && !".".equals(path)) {
                    throw new IllegalStateException(
                        label + " narrowed <exclude domain=\"" + domain + "\" path=\"" + path
                            + "\"> instead of excluding the entire domain (path=\".\")"
                    );
                }
                fullExcludes.add(domain);
            }
        }
        Set<String> missing = new TreeSet<>(REQUIRED_EXCLUDED_DOMAINS);
        missing.removeAll(fullExcludes);
        if (!missing.isEmpty()) {
            throw new IllegalStateException(
                label + " does not exclude all required domains; missing: " + missing
            );
        }
    }

    public static void verifyNativeLibrary(File soFile, File llvmNmExe) {
        if (soFile == null || !soFile.isFile()) {
            throw new IllegalStateException("Release native library not found at " + soFile);
        }
        if (llvmNmExe == null || !llvmNmExe.canExecute()) {
            throw new IllegalStateException("llvm-nm executable not found at " + llvmNmExe);
        }
        List<String> lines = runCommand(List.of(llvmNmExe.getAbsolutePath(), "-D", "--defined-only", soFile.getAbsolutePath()));
        Set<String> jniExports = new TreeSet<>();
        List<String> forbiddenHits = new ArrayList<>();
        for (String line : lines) {
            String trimmed = line.trim();
            if (trimmed.isEmpty()) {
                continue;
            }
            String[] parts = trimmed.split("\\s+");
            String symbol = parts[parts.length - 1];
            if (symbol.startsWith("Java_")) {
                jniExports.add(symbol);
            }
            for (String token : FORBIDDEN_DEBUG_TOKENS) {
                if (symbol.contains(token)) {
                    forbiddenHits.add(symbol);
                }
            }
        }
        if (!jniExports.equals(ALLOWED_RELEASE_JNI_EXPORTS)) {
            throw new IllegalStateException(
                "Release native library " + soFile.getName() + " JNI exports mismatch. Expected exactly "
                    + new TreeSet<>(ALLOWED_RELEASE_JNI_EXPORTS) + ", found " + jniExports
            );
        }
        if (!forbiddenHits.isEmpty()) {
            throw new IllegalStateException(
                "Release native library " + soFile.getName() + " contains forbidden debug symbol(s): " + forbiddenHits
            );
        }

        // Point 11: scan the stripped binary bytes directly for pretend-ring / debug-only literal
        // markers that survive `llvm-strip` even when dynamic JNI exports are exactly the 12 allowed ones.
        byte[] rawSoBytes;
        try {
            rawSoBytes = Files.readAllBytes(soFile.toPath());
        } catch (Exception e) {
            throw new IllegalStateException("Failed to read native library bytes from " + soFile + ": " + e.getMessage(), e);
        }
        List<String> nativeStringHits = new ArrayList<>();
        for (String marker : FORBIDDEN_NATIVE_STRINGS) {
            byte[] needle = marker.getBytes(StandardCharsets.UTF_8);
            if (containsBytes(rawSoBytes, needle)) {
                nativeStringHits.add(marker);
            }
        }
        if (!nativeStringHits.isEmpty()) {
            throw new IllegalStateException(
                "Release native library " + soFile.getName()
                    + " contains forbidden debug/pretend-ring marker string(s): " + nativeStringHits
            );
        }
    }

    private static boolean containsBytes(byte[] haystack, byte[] needle) {
        if (needle.length == 0 || haystack.length < needle.length) {
            return false;
        }
        byte first = needle[0];
        int limit = haystack.length - needle.length;
        for (int i = 0; i <= limit; i++) {
            if (haystack[i] != first) {
                continue;
            }
            boolean match = true;
            for (int j = 1; j < needle.length; j++) {
                if (haystack[i + j] != needle[j]) {
                    match = false;
                    break;
                }
            }
            if (match) {
                return true;
            }
        }
        return false;
    }

    public static boolean verifyDexBytes(String entryName, byte[] dexBytes) {
        if (dexBytes == null || dexBytes.length < 112) {
            throw new IllegalStateException("Invalid DEX file " + entryName + ": too small ("
                + (dexBytes == null ? 0 : dexBytes.length) + " bytes)");
        }
        // Validate standard DEX magic "dex\n0XX\0".
        if (dexBytes[0] != 'd' || dexBytes[1] != 'e' || dexBytes[2] != 'x' || dexBytes[3] != '\n'
            || dexBytes[7] != 0) {
            throw new IllegalStateException("Invalid DEX magic in " + entryName);
        }

        ByteBuffer buf = ByteBuffer.wrap(dexBytes).order(ByteOrder.LITTLE_ENDIAN);
        int stringIdsSize = buf.getInt(56);
        int stringIdsOff = buf.getInt(60);
        int typeIdsSize = buf.getInt(64);
        int typeIdsOff = buf.getInt(68);
        if (stringIdsSize <= 0 || stringIdsOff <= 0 || stringIdsOff + stringIdsSize * 4 > dexBytes.length) {
            throw new IllegalStateException("Malformed DEX string_ids table in " + entryName);
        }
        if (typeIdsSize < 0 || typeIdsOff < 0 || typeIdsOff + typeIdsSize * 4 > dexBytes.length) {
            throw new IllegalStateException("Malformed DEX type_ids table in " + entryName);
        }

        String[] strings = new String[stringIdsSize];
        for (int i = 0; i < stringIdsSize; i++) {
            int dataOff = buf.getInt(stringIdsOff + i * 4);
            if (dataOff < 0 || dataOff >= dexBytes.length) {
                throw new IllegalStateException("Invalid string_data_off in " + entryName + " at index " + i);
            }
            strings[i] = decodeDexString(dexBytes, dataOff);
        }

        List<String> forbiddenClasses = new ArrayList<>();
        for (int i = 0; i < typeIdsSize; i++) {
            int descIdx = buf.getInt(typeIdsOff + i * 4);
            if (descIdx < 0 || descIdx >= strings.length) {
                throw new IllegalStateException("Invalid type_id descriptor index in " + entryName);
            }
            String desc = strings[descIdx];
            for (String token : FORBIDDEN_DEBUG_TOKENS) {
                if (desc.contains(token)) {
                    forbiddenClasses.add(desc);
                }
            }
        }
        if (!forbiddenClasses.isEmpty()) {
            throw new IllegalStateException(
                "Release DEX " + entryName + " contains forbidden debug class descriptor(s): " + forbiddenClasses
            );
        }

        List<String> forbiddenStrings = new ArrayList<>();
        boolean sawEngineInfo = false;
        boolean sawDayScores = false;
        for (String s : strings) {
            if ("nativeEngineInfo".equals(s)) {
                sawEngineInfo = true;
            } else if ("nativeDayScores".equals(s)) {
                sawDayScores = true;
            }
            for (String token : FORBIDDEN_DEBUG_TOKENS) {
                if (s.contains(token)) {
                    forbiddenStrings.add(s);
                }
            }
        }
        if (!forbiddenStrings.isEmpty()) {
            throw new IllegalStateException(
                "Release DEX " + entryName + " contains forbidden debug string(s): " + forbiddenStrings
            );
        }
        return sawEngineInfo && sawDayScores;
    }

    public static void verifyArchiveCodeAndNativeLibs(
        File archiveFile,
        String libDirPrefix,
        String dexEntryPrefix,
        File llvmNmExe
    ) {
        if (archiveFile == null || !archiveFile.isFile()) {
            throw new IllegalStateException("Release archive not found at " + archiveFile);
        }
        String expectedSoEntry = libDirPrefix + "arm64-v8a/libRaavuEngineJNI.so";
        Set<String> requiredSoEntries = Set.of(
            expectedSoEntry,
            libDirPrefix + "arm64-v8a/libc++_shared.so"
        );
        Set<String> allowedSoEntries = Set.of(
            expectedSoEntry,
            libDirPrefix + "arm64-v8a/libc++_shared.so",
            // Bundled by Jetpack Compose (`androidx.graphics:graphics-path`, 16 KB aligned, ~10 KB).
            libDirPrefix + "arm64-v8a/libandroidx.graphics.path.so"
        );

        File tempSo = null;
        try (ZipFile zip = new ZipFile(archiveFile)) {
            Set<String> foundSoEntries = new TreeSet<>();
            int dexCount = 0;
            boolean sawReleaseJniStringsInDex = false;

            Enumeration<? extends ZipEntry> entries = zip.entries();
            while (entries.hasMoreElements()) {
                ZipEntry entry = entries.nextElement();
                String name = entry.getName();
                if (name.startsWith(libDirPrefix) && name.endsWith(".so")) {
                    foundSoEntries.add(name);
                } else if (name.startsWith(dexEntryPrefix) && name.endsWith(".dex")
                    && !name.substring(dexEntryPrefix.length()).contains("/")) {
                    dexCount++;
                    byte[] dexBytes = readAllBytes(zip.getInputStream(entry));
                    if (verifyDexBytes(name, dexBytes)) {
                        sawReleaseJniStringsInDex = true;
                    }
                }
            }

            if (!foundSoEntries.containsAll(requiredSoEntries) || !allowedSoEntries.containsAll(foundSoEntries)) {
                throw new IllegalStateException(
                    "Release archive " + archiveFile.getName() + " native libraries mismatch. Required "
                        + new TreeSet<>(requiredSoEntries) + ", allowed "
                        + new TreeSet<>(allowedSoEntries) + ", found " + foundSoEntries
                );
            }
            if (dexCount == 0) {
                throw new IllegalStateException(
                    "Release archive " + archiveFile.getName() + " contained no DEX files under " + dexEntryPrefix
                );
            }
            if (!sawReleaseJniStringsInDex) {
                throw new IllegalStateException(
                    "Release archive " + archiveFile.getName()
                        + " DEX files did not contain expected NativeEngine JNI method names (nativeEngineInfo / nativeDayScores)"
                );
            }

            ZipEntry soEntry = zip.getEntry(expectedSoEntry);
            tempSo = Files.createTempFile("raavu-verify-release-", ".so").toFile();
            try (InputStream in = zip.getInputStream(soEntry);
                 FileOutputStream out = new FileOutputStream(tempSo)) {
                in.transferTo(out);
            }
            verifyNativeLibrary(tempSo, llvmNmExe);

            // Verify 16 KB ELF64 PT_LOAD alignment for any third-party allowlisted native library
            // (such as Compose's libandroidx.graphics.path.so) so allowlisting never hides a 4 KB .so.
            String composePathEntry = libDirPrefix + "arm64-v8a/libandroidx.graphics.path.so";
            if (foundSoEntries.contains(composePathEntry)) {
                byte[] composeBytes = readAllBytes(zip.getInputStream(zip.getEntry(composePathEntry)));
                verifyElf64PageAlignment(composePathEntry, composeBytes);
            }
        } catch (IllegalStateException e) {
            throw e;
        } catch (Exception e) {
            throw new IllegalStateException(
                "Failed to verify release archive " + archiveFile.getName() + ": " + e.getMessage(), e
            );
        } finally {
            if (tempSo != null) {
                //noinspection ResultOfMethodCallIgnored
                tempSo.delete();
            }
        }
    }

    /**
     * Parses an ELF64 little-endian binary header and verifies every PT_LOAD segment has
     * p_align >= 0x4000 (16 KB) and a power-of-two alignment.
     */
    public static void verifyElf64PageAlignment(String entryName, byte[] elf) {
        if (elf == null || elf.length < 64
            || elf[0] != 0x7F || elf[1] != 'E' || elf[2] != 'L' || elf[3] != 'F') {
            throw new IllegalStateException(
                "Release native library " + entryName + " is not a valid ELF64 binary."
            );
        }
        int elfClass = elf[4] & 0xFF;
        int elfData = elf[5] & 0xFF;
        if (elfClass != 2 || elfData != 1) {
            throw new IllegalStateException(
                "Release native library " + entryName + " must be 64-bit little-endian ELF."
            );
        }
        long ePhoff = readU64LE(elf, 32);
        int ePhentsize = readU16LE(elf, 54);
        int ePhnum = readU16LE(elf, 56);
        if (ePhentsize < 56 || ePhnum <= 0 || ePhoff < 0 || ePhoff + (long) ePhentsize * ePhnum > elf.length) {
            throw new IllegalStateException(
                "Release native library " + entryName + " has invalid ELF64 program headers."
            );
        }
        int loadSegments = 0;
        for (int i = 0; i < ePhnum; i++) {
            int off = (int) (ePhoff + (long) i * ePhentsize);
            int pType = readU32LE(elf, off);
            if (pType == 1) { // PT_LOAD
                loadSegments++;
                long pAlign = readU64LE(elf, off + 48);
                if (pAlign < 0x4000L || (pAlign & (pAlign - 1L)) != 0L) {
                    throw new IllegalStateException(
                        "Release native library " + entryName + " PT_LOAD segment " + i
                            + " is not 16 KB aligned (p_align=0x" + Long.toHexString(pAlign) + ")."
                    );
                }
            }
        }
        if (loadSegments == 0) {
            throw new IllegalStateException(
                "Release native library " + entryName + " has no PT_LOAD segments."
            );
        }
    }

    private static int readU16LE(byte[] b, int off) {
        return (b[off] & 0xFF) | ((b[off + 1] & 0xFF) << 8);
    }

    private static int readU32LE(byte[] b, int off) {
        return (b[off] & 0xFF)
            | ((b[off + 1] & 0xFF) << 8)
            | ((b[off + 2] & 0xFF) << 16)
            | ((b[off + 3] & 0xFF) << 24);
    }

    private static long readU64LE(byte[] b, int off) {
        long lo = readU32LE(b, off) & 0xFFFFFFFFL;
        long hi = readU32LE(b, off + 4) & 0xFFFFFFFFL;
        return lo | (hi << 32);
    }

    private static boolean isExplicitFalse(String value) {
        return "false".equals(value) || "(type 0x12)0x0".equals(value);
    }

    private static boolean isNeverForLocationFlags(String value) {
        if (value == null) {
            return false;
        }
        if ("neverForLocation".equals(value)) {
            return true;
        }
        String raw = value;
        if (raw.startsWith("(type 0x11)")) {
            raw = raw.substring("(type 0x11)".length());
        }
        if (raw.startsWith("0x") || raw.startsWith("0X")) {
            try {
                long bits = Long.parseLong(raw.substring(2), 16);
                return (bits & 0x00010000L) != 0L;
            } catch (NumberFormatException ignored) {
                return false;
            }
        }
        return false;
    }

    private static String parseResourceRefId(String ref, String attrName, String apkName) {
        if (ref == null) {
            throw new IllegalStateException("Packaged APK " + apkName + " is missing " + attrName);
        }
        Matcher m = RES_ALIAS.matcher(ref.trim());
        if (!m.matches()) {
            throw new IllegalStateException(
                "Packaged APK " + apkName + " attribute " + attrName
                    + " must reference a compiled @0x... XML resource (was: " + ref + ")"
            );
        }
        return m.group(1).toLowerCase(Locale.ROOT);
    }

    private static XmlTreeNode parseAapt2XmlTree(List<String> lines, String label) {
        Deque<XmlTreeNode> stack = new ArrayDeque<>();
        XmlTreeNode root = null;
        for (String line : lines) {
            if (line.trim().isEmpty()) {
                continue;
            }
            int indent = leadingSpaces(line);
            String trimmed = line.substring(indent);
            if (trimmed.startsWith("N:")) {
                continue;
            }
            if (trimmed.startsWith("E:")) {
                Matcher m = XMLTREE_ELEMENT.matcher(trimmed);
                if (!m.matches()) {
                    throw new IllegalStateException("Unrecognized aapt2 xmltree element in " + label + ": " + trimmed);
                }
                XmlTreeNode node = new XmlTreeNode(m.group(1), indent);
                while (!stack.isEmpty() && stack.peek().indent >= indent) {
                    stack.pop();
                }
                if (stack.isEmpty()) {
                    if (root != null) {
                        throw new IllegalStateException("Multiple root elements in aapt2 xmltree " + label);
                    }
                    root = node;
                } else {
                    stack.peek().children.add(node);
                }
                stack.push(node);
            } else if (trimmed.startsWith("A:")) {
                if (stack.isEmpty()) {
                    throw new IllegalStateException("Orphan attribute in aapt2 xmltree " + label + ": " + trimmed);
                }
                String body = trimmed.substring(2).trim();
                int eq = body.indexOf('=');
                if (eq <= 0) {
                    throw new IllegalStateException("Malformed attribute in aapt2 xmltree " + label + ": " + trimmed);
                }
                String rawKey = body.substring(0, eq).trim();
                String key = XMLTREE_ATTR_KEY_ID.matcher(rawKey).replaceFirst("");
                String rawVal = body.substring(eq + 1).trim();
                String value = extractAapt2AttrValue(rawVal, label);
                stack.peek().attrs.put(key, value);
            }
        }
        if (root == null) {
            throw new IllegalStateException("Empty aapt2 xmltree output for " + label);
        }
        return root;
    }

    private static String extractAapt2AttrValue(String rawVal, String label) {
        if (rawVal.startsWith("\"")) {
            StringBuilder sb = new StringBuilder();
            boolean escaped = false;
            int endIdx = -1;
            for (int i = 1; i < rawVal.length(); i++) {
                char c = rawVal.charAt(i);
                if (escaped) {
                    sb.append(c);
                    escaped = false;
                } else if (c == '\\') {
                    escaped = true;
                } else if (c == '"') {
                    endIdx = i;
                    break;
                } else {
                    sb.append(c);
                }
            }
            if (endIdx < 0) {
                throw new IllegalStateException("Unterminated string attribute in " + label + ": " + rawVal);
            }
            return sb.toString();
        }
        return rawVal;
    }

    private static Map<String, Aapt2Resource> parseAapt2Resources(List<String> lines) {
        Map<String, Aapt2Resource> resources = new HashMap<>();
        Aapt2Resource current = null;
        int currentIndent = -1;

        for (String line : lines) {
            if (line.trim().isEmpty()) {
                continue;
            }
            int indent = leadingSpaces(line);
            String trimmed = line.substring(indent);

            if (current != null && indent <= currentIndent) {
                current = null;
                currentIndent = -1;
            }

            Matcher decl = RES_DECLARATION.matcher(trimmed);
            if (decl.matches()) {
                String resId = decl.group(1).toLowerCase(Locale.ROOT);
                String resName = decl.group(2);
                current = new Aapt2Resource(resId, resName);
                currentIndent = indent;
                resources.put(resId, current);
                continue;
            }

            if (current != null && trimmed.startsWith("(")) {
                Matcher cfg = RES_CONFIG_LINE.matcher(trimmed);
                if (!cfg.matches()) {
                    current.values.add(Aapt2ResourceValue.unsupported("", trimmed));
                    continue;
                }
                String config = cfg.group(1).isEmpty() ? "default" : cfg.group(1);
                String rest = cfg.group(2).trim();
                Matcher fileMatcher = RES_FILE_XML.matcher(rest);
                if (fileMatcher.matches()) {
                    current.values.add(Aapt2ResourceValue.xmlFile(config, fileMatcher.group(1)));
                } else {
                    Matcher aliasMatcher = RES_ALIAS.matcher(rest);
                    if (aliasMatcher.matches()) {
                        current.values.add(Aapt2ResourceValue.alias(config, aliasMatcher.group(1).toLowerCase(Locale.ROOT)));
                    } else {
                        current.values.add(Aapt2ResourceValue.unsupported(config, rest));
                    }
                }
            }
        }
        return resources;
    }

    private static ResolvedXmlResource resolvePackagedXmlResource(
        String rootResId,
        Map<String, Aapt2Resource> table,
        String attrName,
        String apkName
    ) {
        Aapt2Resource rootRes = table.get(rootResId);
        if (rootRes == null) {
            throw new IllegalStateException(
                "Packaged APK " + apkName + " " + attrName + "=@" + rootResId + " not found in resource table"
            );
        }
        String canonicalName = rootRes.name;
        int slash = canonicalName.indexOf('/');
        String canonicalFileName = (slash >= 0 ? canonicalName.substring(slash + 1) : canonicalName) + ".xml";

        List<PackagedXmlVariant> variants = new ArrayList<>();
        Set<String> visited = new HashSet<>();
        collectXmlVariants(rootResId, table, attrName, apkName, visited, variants);
        if (variants.isEmpty()) {
            throw new IllegalStateException(
                "Packaged APK " + apkName + " " + attrName + "=@" + rootResId + " (" + canonicalName
                    + ") resolved to zero packaged XML files"
            );
        }
        return new ResolvedXmlResource(canonicalFileName, variants);
    }

    private static void collectXmlVariants(
        String resId,
        Map<String, Aapt2Resource> table,
        String attrName,
        String apkName,
        Set<String> visited,
        List<PackagedXmlVariant> out
    ) {
        if (!visited.add(resId)) {
            throw new IllegalStateException(
                "Resource alias cycle while resolving " + attrName + "=@" + resId + " in " + apkName
            );
        }
        Aapt2Resource res = table.get(resId);
        if (res == null) {
            throw new IllegalStateException(
                "Missing alias target @" + resId + " for " + attrName + " in " + apkName
            );
        }
        if (res.values.isEmpty()) {
            throw new IllegalStateException(
                "Packaged resource @" + resId + " (" + res.name + ") for " + attrName + " has no entries in " + apkName
            );
        }
        for (Aapt2ResourceValue val : res.values) {
            if (val.xmlPath != null) {
                out.add(new PackagedXmlVariant(val.config, val.xmlPath));
            } else if (val.aliasId != null) {
                collectXmlVariants(val.aliasId, table, attrName, apkName, visited, out);
            } else {
                throw new IllegalStateException(
                    "Unsupported resource value for " + attrName + " @" + resId + " (" + val.config + ") in "
                        + apkName + ": " + val.unsupportedDetail
                );
            }
        }
    }

    private static int leadingSpaces(String line) {
        int i = 0;
        while (i < line.length() && line.charAt(i) == ' ') {
            i++;
        }
        return i;
    }

    private static String decodeDexString(byte[] dex, int offset) {
        int pos = offset;
        // Skip ULEB128 UTF-16 code unit length prefix.
        while (pos < dex.length) {
            int b = dex[pos++] & 0xFF;
            if ((b & 0x80) == 0) {
                break;
            }
        }
        int start = pos;
        while (pos < dex.length && dex[pos] != 0) {
            pos++;
        }
        return new String(dex, start, pos - start, StandardCharsets.UTF_8);
    }

    private static byte[] readAllBytes(InputStream in) throws Exception {
        try (InputStream stream = in; ByteArrayOutputStream out = new ByteArrayOutputStream()) {
            stream.transferTo(out);
            return out.toByteArray();
        }
    }

    private static List<String> runCommand(List<String> cmd) {
        try {
            Process proc = new ProcessBuilder(cmd).redirectErrorStream(true).start();
            List<String> lines = new ArrayList<>();
            try (BufferedReader reader = new BufferedReader(
                new InputStreamReader(proc.getInputStream(), StandardCharsets.UTF_8))) {
                String line;
                while ((line = reader.readLine()) != null) {
                    lines.add(line);
                }
            }
            int rc = proc.waitFor();
            if (rc != 0) {
                throw new IllegalStateException(
                    "Command failed (exit " + rc + "): " + String.join(" ", cmd) + "\n" + String.join("\n", lines)
                );
            }
            return lines;
        } catch (IllegalStateException e) {
            throw e;
        } catch (Exception e) {
            throw new IllegalStateException("Failed to execute " + cmd.get(0) + ": " + e.getMessage(), e);
        }
    }

    private static Document parseXml(File file, boolean namespaceAware) {
        try {
            DocumentBuilderFactory factory = DocumentBuilderFactory.newInstance();
            factory.setNamespaceAware(namespaceAware);
            return factory.newDocumentBuilder().parse(file);
        } catch (Exception e) {
            throw new IllegalStateException("Failed to parse XML " + file + ": " + e.getMessage(), e);
        }
    }

    private static String getAndroidAttr(Node node, String localName) {
        if (node.getAttributes() == null) {
            return null;
        }
        Node attr = node.getAttributes().getNamedItemNS(ANDROID_NS, localName);
        return attr != null ? attr.getNodeValue() : null;
    }

    private static File resolveXmlResource(String ref, File resXmlDir, String attrName) {
        if (ref == null || !ref.startsWith("@xml/")) {
            throw new IllegalStateException(
                "Merged release manifest must declare " + attrName + "=\"@xml/...\" (was: " + ref + ")"
            );
        }
        String xmlName = ref.substring("@xml/".length()) + ".xml";
        File xmlFile = new File(resXmlDir, xmlName);
        if (!xmlFile.isFile()) {
            throw new IllegalStateException(
                "Manifest " + attrName + "=" + ref + " references missing XML file: " + xmlFile
            );
        }
        return xmlFile;
    }

    private static final class XmlTreeNode {
        final String tag;
        final int indent;
        final Map<String, String> attrs = new LinkedHashMap<>();
        final List<XmlTreeNode> children = new ArrayList<>();

        XmlTreeNode(String tag, int indent) {
            this.tag = tag;
            this.indent = indent;
        }

        String attr(String name) {
            return attrs.get(name);
        }

        String androidAttr(String localName) {
            String full = attrs.get(ANDROID_NS + ":" + localName);
            if (full != null) {
                return full;
            }
            return attrs.get("android:" + localName);
        }

        List<XmlTreeNode> directChildren(String childTag) {
            List<XmlTreeNode> out = new ArrayList<>();
            for (XmlTreeNode child : children) {
                if (childTag.equals(child.tag)) {
                    out.add(child);
                }
            }
            return out;
        }

        List<XmlTreeNode> allDescendants() {
            List<XmlTreeNode> out = new ArrayList<>();
            for (XmlTreeNode child : children) {
                out.add(child);
                out.addAll(child.allDescendants());
            }
            return out;
        }
    }

    private static final class Aapt2Resource {
        final String id;
        final String name;
        final List<Aapt2ResourceValue> values = new ArrayList<>();

        Aapt2Resource(String id, String name) {
            this.id = id;
            this.name = name;
        }
    }

    private static final class Aapt2ResourceValue {
        final String config;
        final String xmlPath;
        final String aliasId;
        final String unsupportedDetail;

        private Aapt2ResourceValue(String config, String xmlPath, String aliasId, String unsupportedDetail) {
            this.config = config;
            this.xmlPath = xmlPath;
            this.aliasId = aliasId;
            this.unsupportedDetail = unsupportedDetail;
        }

        static Aapt2ResourceValue xmlFile(String config, String xmlPath) {
            return new Aapt2ResourceValue(config, xmlPath, null, null);
        }

        static Aapt2ResourceValue alias(String config, String aliasId) {
            return new Aapt2ResourceValue(config, null, aliasId, null);
        }

        static Aapt2ResourceValue unsupported(String config, String detail) {
            return new Aapt2ResourceValue(config, null, null, detail);
        }
    }

    private static final class PackagedXmlVariant {
        final String config;
        final String apkPath;

        PackagedXmlVariant(String config, String apkPath) {
            this.config = config;
            this.apkPath = apkPath;
        }
    }

    private static final class ResolvedXmlResource {
        final String canonicalFileName;
        final List<PackagedXmlVariant> variants;

        ResolvedXmlResource(String canonicalFileName, List<PackagedXmlVariant> variants) {
            this.canonicalFileName = canonicalFileName;
            this.variants = variants;
        }
    }
}
