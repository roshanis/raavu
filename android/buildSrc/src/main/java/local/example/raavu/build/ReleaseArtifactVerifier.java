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
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.TreeSet;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import javax.xml.parsers.DocumentBuilderFactory;

/**
 * Verifies the actual shipped Release artifacts (merged manifest, referenced backup rules,
 * stripped Release libRaavuEngineJNI.so dynamic JNI exports, and R8-minified DEX classes/strings).
 */
public final class ReleaseArtifactVerifier {
    public static final String ANDROID_NS = "http://schemas.android.com/apk/res/android";

    // Explicit permission allowlist (empty in Part 1).
    public static final Set<String> ALLOWED_PERMISSIONS = Set.of();

    // Required domains that must be fully excluded in backup_rules.xml and data_extraction_rules.xml.
    public static final Set<String> REQUIRED_EXCLUDED_DOMAINS = Set.of(
        "root", "file", "database", "sharedpref", "external"
    );

    // Exact JNI exports permitted in Release libRaavuEngineJNI.so.
    public static final Set<String> ALLOWED_RELEASE_JNI_EXPORTS = Set.of(
        "Java_local_example_raavu_engine_NativeEngine_nativeEngineInfo",
        "Java_local_example_raavu_engine_NativeEngine_nativeDayScores"
    );

    // Debug-only symbols/classes/strings that must never ship in Release .so or .dex.
    public static final List<String> FORBIDDEN_DEBUG_TOKENS = List.of(
        "DebugNativeEngine",
        "nativeSeedSampleDatabase",
        "nativeProbeRuntime",
        "SampleDatabase",
        "ConcurrencyProbeActor",
        "sample-raavu-part1.db",
        "raavu.android.probe"
    );

    private ReleaseArtifactVerifier() {}

    public static void verifyManifestAndBackupRules(File mergedManifest, File resXmlDir) {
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
                if (!ALLOWED_PERMISSIONS.contains(perm)) {
                    unexpectedPermissions.add(perm);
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
        if (!"false".equals(allowBackup)) {
            throw new IllegalStateException(
                "Merged release manifest must set android:allowBackup=\"false\" (was: " + allowBackup + ")"
            );
        }
        String debuggable = getAndroidAttr(appNode, "debuggable");
        if ("true".equals(debuggable)) {
            throw new IllegalStateException(
                "Merged release manifest must not set android:debuggable=\"true\""
            );
        }

        String dataExtractionRef = getAndroidAttr(appNode, "dataExtractionRules");
        String fullBackupRef = getAndroidAttr(appNode, "fullBackupContent");
        File dataExtractionXml = resolveXmlResource(dataExtractionRef, resXmlDir, "android:dataExtractionRules");
        File fullBackupXml = resolveXmlResource(fullBackupRef, resXmlDir, "android:fullBackupContent");

        verifyDataExtractionRulesXml(dataExtractionXml);
        verifyFullBackupContentXml(fullBackupXml);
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
                String domain = elem.getAttribute("domain").trim();
                String path = elem.hasAttribute("path") ? elem.getAttribute("path").trim() : "";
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

    public static void verifyShippedArchive(
        File archiveFile,
        String libDirPrefix,
        String dexEntryPrefix,
        File llvmNmExe,
        File mergedManifest,
        File resXmlDir
    ) {
        if (archiveFile == null || !archiveFile.isFile()) {
            throw new IllegalStateException("Release archive not found at " + archiveFile);
        }
        verifyManifestAndBackupRules(mergedManifest, resXmlDir);

        String expectedSoEntry = libDirPrefix + "arm64-v8a/libRaavuEngineJNI.so";
        Set<String> allowedSoEntries = Set.of(
            expectedSoEntry,
            libDirPrefix + "arm64-v8a/libc++_shared.so"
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

            if (!foundSoEntries.equals(allowedSoEntries)) {
                throw new IllegalStateException(
                    "Release archive " + archiveFile.getName() + " native libraries mismatch. Expected "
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
}
