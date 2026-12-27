package local.example.raavu.build;

import org.gradle.api.DefaultTask;
import org.gradle.api.GradleException;
import org.gradle.api.file.RegularFileProperty;
import org.gradle.api.tasks.InputFile;
import org.gradle.api.tasks.TaskAction;
import org.w3c.dom.Document;
import org.w3c.dom.Node;
import org.w3c.dom.NodeList;

import java.io.File;
import java.util.Set;
import javax.xml.parsers.DocumentBuilderFactory;

public abstract class VerifyReleaseManifestPrivacyTask extends DefaultTask {
    private static final String ANDROID_NS = "http://schemas.android.com/apk/res/android";
    private static final Set<String> FORBIDDEN_PERMISSIONS = Set.of(
        "android.permission.INTERNET",
        "android.permission.ACCESS_NETWORK_STATE",
        "android.permission.ACCESS_FINE_LOCATION",
        "android.permission.ACCESS_COARSE_LOCATION"
    );

    @InputFile
    public abstract RegularFileProperty getMergedManifest();

    @TaskAction
    public void verify() throws Exception {
        File manifest = getMergedManifest().get().getAsFile();
        if (!manifest.isFile()) {
            throw new GradleException("Merged release manifest not found at " + manifest);
        }
        DocumentBuilderFactory factory = DocumentBuilderFactory.newInstance();
        factory.setNamespaceAware(true);
        Document doc = factory.newDocumentBuilder().parse(manifest);

        NodeList permissions = doc.getElementsByTagName("uses-permission");
        for (int i = 0; i < permissions.getLength(); i++) {
            Node item = permissions.item(i);
            Node attr = item.getAttributes() != null
                ? item.getAttributes().getNamedItemNS(ANDROID_NS, "name")
                : null;
            String perm = attr != null ? attr.getNodeValue() : null;
            if (perm != null && FORBIDDEN_PERMISSIONS.contains(perm)) {
                throw new GradleException("Forbidden permission in merged release manifest: " + perm);
            }
        }
        Node appNode = doc.getElementsByTagName("application").item(0);
        if (appNode == null) {
            throw new GradleException("No <application> element in merged release manifest");
        }
        Node allowBackupAttr = appNode.getAttributes() != null
            ? appNode.getAttributes().getNamedItemNS(ANDROID_NS, "allowBackup")
            : null;
        String allowBackup = allowBackupAttr != null ? allowBackupAttr.getNodeValue() : null;
        if (!"false".equals(allowBackup)) {
            throw new GradleException(
                "Merged release manifest must set android:allowBackup=\"false\" (was: " + allowBackup + ")"
            );
        }
        Node rulesAttr = appNode.getAttributes() != null
            ? appNode.getAttributes().getNamedItemNS(ANDROID_NS, "dataExtractionRules")
            : null;
        String rules = rulesAttr != null ? rulesAttr.getNodeValue() : null;
        if (rules == null || rules.isBlank()) {
            throw new GradleException("Merged release manifest must declare android:dataExtractionRules");
        }
        getLogger().lifecycle(
            "Verified merged release manifest privacy rules: 0 forbidden permissions, allowBackup=false."
        );
    }
}
