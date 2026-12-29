package local.example.raavu

import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Audits every user-facing string literal in `android/app/src/main` (Kotlin sources and XML
 * string resources) to ensure no Apple/iOS-specific terms or left-out 0.7.5 features leak into
 * the Android UI. Complements `SetupAndSettingsBridgeTests.testAndroidWordingAuditHasZeroAppleTerms`
 * on the Swift side.
 */
class AndroidStringsAuditTest {
    companion object {
        private val FORBIDDEN_TERMS: List<Regex> = listOf(
            Regex("""\biPhone\b""", RegexOption.IGNORE_CASE),
            Regex("""\biOS\b"""),
            Regex("""\biCloud\b""", RegexOption.IGNORE_CASE),
            Regex("""\bFace ID\b""", RegexOption.IGNORE_CASE),
            Regex("""\bTouch ID\b""", RegexOption.IGNORE_CASE),
            Regex("""\bFiles app\b""", RegexOption.IGNORE_CASE),
            Regex("""\bControl Center\b""", RegexOption.IGNORE_CASE),
            Regex("""\bApple Health\b""", RegexOption.IGNORE_CASE),
            Regex("""\bTestFlight\b""", RegexOption.IGNORE_CASE),
            Regex("""\bMac folder\b""", RegexOption.IGNORE_CASE),
            Regex("""\bDream diary\b""", RegexOption.IGNORE_CASE),
            Regex("""\bHealth Connect\b""", RegexOption.IGNORE_CASE),
            Regex("""\bAsk Raavu\b""", RegexOption.IGNORE_CASE),
            Regex("""\bDoctor report\b""", RegexOption.IGNORE_CASE)
        )

        private val STRING_LITERAL_REGEX = Regex(""""((?:\\.|[^"\\])*)"""")
    }

    private fun mainSrcDir(): File {
        val prop = System.getProperty("raavu.appSrcDir")
        val dir = File(if (!prop.isNullOrBlank()) prop else "src", "main")
        assertTrue("Expected android/app/src/main at $dir", dir.isDirectory)
        return dir
    }

    private fun stripKotlinComments(source: String): String {
        val out = StringBuilder(source.length)
        var i = 0
        var inString = false
        var inLineComment = false
        var inBlockComment = false
        while (i < source.length) {
            val c = source[i]
            val next = if (i + 1 < source.length) source[i + 1] else '\u0000'
            when {
                inLineComment -> {
                    if (c == '\n') {
                        inLineComment = false
                        out.append('\n')
                    }
                    i++
                }
                inBlockComment -> {
                    if (c == '*' && next == '/') {
                        inBlockComment = false
                        i += 2
                    } else {
                        if (c == '\n') out.append('\n')
                        i++
                    }
                }
                inString -> {
                    out.append(c)
                    if (c == '\\' && i + 1 < source.length) {
                        out.append(next)
                        i += 2
                    } else {
                        if (c == '"') inString = false
                        i++
                    }
                }
                else -> {
                    if (c == '/' && next == '/') {
                        inLineComment = true
                        i += 2
                    } else if (c == '/' && next == '*') {
                        inBlockComment = true
                        i += 2
                    } else {
                        if (c == '"') inString = true
                        out.append(c)
                        i++
                    }
                }
            }
        }
        return out.toString()
    }

    @Test
    fun mainSourceStringLiteralsContainNoAppleOrLeftOutTerms() {
        val root = mainSrcDir()
        val violations = mutableListOf<String>()

        root.walkTopDown()
            .filter { it.isFile && (it.extension == "kt" || it.name == "strings.xml") }
            .forEach { file ->
                val rel = file.relativeTo(root).path
                if (file.extension == "kt") {
                    val stripped = stripKotlinComments(file.readText())
                    for (match in STRING_LITERAL_REGEX.findAll(stripped)) {
                        val literal = match.groupValues[1]
                        for (pattern in FORBIDDEN_TERMS) {
                            if (pattern.containsMatchIn(literal)) {
                                violations.add("$rel matched ${pattern.pattern} in \"$literal\"")
                            }
                        }
                    }
                } else {
                    val xml = file.readText()
                    for (pattern in FORBIDDEN_TERMS) {
                        if (pattern.containsMatchIn(xml)) {
                            violations.add("$rel matched ${pattern.pattern}")
                        }
                    }
                }
            }

        assertTrue(
            "Found forbidden iPhone/iOS or left-out feature wording in Android main sources:\n" +
                violations.joinToString("\n"),
            violations.isEmpty()
        )
    }
}
