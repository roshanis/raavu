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
            Regex("""\bstarlings?\b""", RegexOption.IGNORE_CASE),
            Regex("""\bFly again\b""", RegexOption.IGNORE_CASE),
            Regex("""\bfirefl(?:y|ies)\b""", RegexOption.IGNORE_CASE),
            Regex("""\bbutterfl(?:y|ies)\b""", RegexOption.IGNORE_CASE),
            Regex("""\bApple Watch\b""", RegexOption.IGNORE_CASE),
            Regex("""\bwatch workouts?\b""", RegexOption.IGNORE_CASE),
            Regex("""\bsparkles?\b""", RegexOption.IGNORE_CASE),
            Regex("""\bHealth Connect\b""", RegexOption.IGNORE_CASE),
            Regex("""\bAsk Raavu\b""", RegexOption.IGNORE_CASE),
            Regex("""\bDoctor report\b""", RegexOption.IGNORE_CASE)
        )
    }

    private fun mainSrcDir(): File {
        val prop = System.getProperty("raavu.appSrcDir")
        val dir = File(if (!prop.isNullOrBlank()) prop else "src", "main")
        assertTrue("Expected android/app/src/main at $dir", dir.isDirectory)
        return dir
    }

    /**
     * Iterative Kotlin string-literal extractor (regular `"..."` and raw `"""..."""`) that skips
     * line comments, block comments, and character literals (`'"'`, `'\\'`, etc.) without using
     * recursive regex alternation (`Pattern.java` stack overflow on Linux JVMs).
     */
    internal fun extractKotlinStringLiterals(source: String): List<String> {
        val literals = mutableListOf<String>()
        var i = 0
        val n = source.length
        while (i < n) {
            val c = source[i]
            val next = if (i + 1 < n) source[i + 1] else '\u0000'
            when {
                c == '/' && next == '/' -> {
                    i += 2
                    while (i < n && source[i] != '\n') i++
                }
                c == '/' && next == '*' -> {
                    i += 2
                    var depth = 1
                    while (i < n && depth > 0) {
                        if (i + 1 < n && source[i] == '/' && source[i + 1] == '*') {
                            depth++
                            i += 2
                        } else if (i + 1 < n && source[i] == '*' && source[i + 1] == '/') {
                            depth--
                            i += 2
                        } else {
                            i++
                        }
                    }
                }
                c == '\'' -> {
                    i++
                    while (i < n) {
                        if (source[i] == '\\' && i + 1 < n) {
                            i += 2
                        } else if (source[i] == '\'') {
                            i++
                            break
                        } else {
                            i++
                        }
                    }
                }
                c == '"' && i + 2 < n && source[i + 1] == '"' && source[i + 2] == '"' -> {
                    i += 3
                    val start = i
                    while (i + 2 < n && !(source[i] == '"' && source[i + 1] == '"' && source[i + 2] == '"')) {
                        i++
                    }
                    val end = if (i + 2 < n) i else n
                    literals.add(source.substring(start, end))
                    i = if (i + 2 < n) i + 3 else n
                }
                c == '"' -> {
                    i++
                    val sb = StringBuilder()
                    while (i < n) {
                        val ch = source[i]
                        if (ch == '\\' && i + 1 < n) {
                            sb.append(ch).append(source[i + 1])
                            i += 2
                        } else if (ch == '"') {
                            i++
                            break
                        } else {
                            sb.append(ch)
                            i++
                        }
                    }
                    literals.add(sb.toString())
                }
                else -> i++
            }
        }
        return literals
    }

    internal fun findForbiddenKotlinLiterals(source: String): List<String> {
        val matches = mutableListOf<String>()
        for (literal in extractKotlinStringLiterals(source)) {
            for (pattern in FORBIDDEN_TERMS) {
                if (pattern.containsMatchIn(literal)) {
                    matches.add("${pattern.pattern} in \"$literal\"")
                }
            }
        }
        return matches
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
                    for (hit in findForbiddenKotlinLiterals(file.readText())) {
                        violations.add("$rel matched $hit")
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

    @Test
    fun extractorHandlesCharLiteralsRawStringsAndLongFilesWithoutStackOverflow() {
        val sample = buildString {
            append("val q = '\"'\n")
            append("val esc = '\\\\'\n")
            append("// comment with iPhone\n")
            append("/* nested /* iOS */ comment */\n")
            append("val a = \"hello \\\"world\\\"\"\n")
            append("val b = \"\"\"raw line\nwith value\"\"\"\n")
            repeat(5_000) { append("val x$it = '\"'\n") }
            append("val tail = \"done\"\n")
        }
        val literals = extractKotlinStringLiterals(sample)
        assertTrue(literals.contains("hello \\\"world\\\""))
        assertTrue(literals.contains("raw line\nwith value"))
        assertTrue(literals.contains("done"))
        assertTrue("Comments must be excluded", literals.none { it.contains("iPhone") || it.contains("iOS") })
        assertTrue("Clean sample should have zero forbidden hits", findForbiddenKotlinLiterals(sample).isEmpty())

        // Point 1: A forbidden word appearing AFTER a `'"'` character literal (and inside a `"""`
        // raw string after `'"'`) must STILL be found by the audit!
        val badAfterCharQuote = """
            val quote = '"'
            val backslash = '\\'
            val msg = "Open settings on your iPhone."
            val raw = ${"\"\"\""}Sync with Apple Health${"\"\"\""}
            val icon = "sparkles"
            val missing = "Starlings and Apple Watch workouts"
        """.trimIndent()
        val hits = findForbiddenKotlinLiterals(badAfterCharQuote)
        assertTrue("Expected forbidden 'iPhone' after '\"' to be caught: $hits", hits.any { it.contains("iPhone") })
        assertTrue("Expected forbidden 'Apple Health' in raw string after '\"' to be caught: $hits", hits.any { it.contains("Apple Health") })
        assertTrue("Expected forbidden 'sparkles' to be caught: $hits", hits.any { it.contains("sparkles") })
        assertTrue("Expected forbidden 'Starlings' to be caught: $hits", hits.any { it.contains("Starlings") })
        assertTrue("Expected forbidden 'Apple Watch' to be caught: $hits", hits.any { it.contains("Apple Watch") })
    }
}
