package local.example.raavu

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/**
 * Verifies android/scripts/run-swift-tests-on-emulator.sh refuses non-emulator serials,
 * unconnected serials, and devices that do not report emulator properties BEFORE issuing
 * any destructive or staging adb commands, and uses a unique per-run temp directory.
 */
class RunSwiftTestsScriptTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private fun androidRoot(): File {
        val srcProp = System.getProperty("raavu.appSrcDir")
        val appDir = if (!srcProp.isNullOrBlank()) checkNotNull(File(srcProp).parentFile) else File(".").canonicalFile
        return checkNotNull(appDir.parentFile)
    }

    private fun repoScriptFile(): File {
        val script = File(androidRoot(), "scripts/run-swift-tests-on-emulator.sh")
        assertTrue("Expected run-swift-tests-on-emulator.sh at $script", script.isFile)
        return script
    }

    private fun makeFakeAdb(
        logFile: File,
        devicesOutput: String,
        kernelQemu: String = "0",
        bootQemu: String = "1",
        mktempPath: String = "/data/local/tmp/raavu-tests.run123",
        mktempExtraNoiseLine: String = "",
        runnerExitCode: Int = 0,
        sendTermOnPushTarget: String = ""
    ): File {
        val adb = File(tempFolder.newFolder("adb-${System.nanoTime()}"), "adb")
        val fakeDeviceBin = tempFolder.newFolder("device-bin-${System.nanoTime()}")
        // Fake device-side mktemp & rmdir so the script's real remote validation shell snippet runs end-to-end.
        File(fakeDeviceBin, "mktemp").apply {
            writeText(
                """
                #!/usr/bin/env bash
                printf 'remote-mktemp %s\n' "$mktempPath" >> "${logFile.absolutePath}"
                printf '%s\n' "$mktempPath"
                exit 0
                """.trimIndent() + "\n"
            )
            setExecutable(true)
        }
        File(fakeDeviceBin, "rmdir").apply {
            writeText(
                """
                #!/usr/bin/env bash
                printf 'remote-rmdir %s\n' "$*" >> "${logFile.absolutePath}"
                exit 0
                """.trimIndent() + "\n"
            )
            setExecutable(true)
        }
        adb.writeText(
            """
            #!/usr/bin/env bash
            printf '%s\n' "$*" >> "${logFile.absolutePath}"
            if [ "${'$'}{1:-}" = "devices" ]; then
                printf '%s\n' "List of devices attached"
                printf '%s\n' "$devicesOutput"
                exit 0
            fi
            if [ -n "$sendTermOnPushTarget" ] && [ "${'$'}{1:-}" = "-s" ] && [ "${'$'}{3:-}" = "push" ]; then
                case "${'$'}{5:-}" in
                    *"$sendTermOnPushTarget"*)
                        kill -TERM ${'$'}PPID
                        sleep 0.2
                        exit 0
                        ;;
                esac
            fi
            if [ "${'$'}{1:-}" = "-s" ] && [ "${'$'}{3:-}" = "shell" ]; then
                shift 3
                cmd="$*"
                case "${'$'}cmd" in
                    "getprop ro.kernel.qemu")
                        echo "$kernelQemu"
                        exit 0
                        ;;
                    "getprop ro.boot.qemu")
                        echo "$bootQemu"
                        exit 0
                        ;;
                    "getconf PAGESIZE")
                        echo "16384"
                        exit 0
                        ;;
                    "getprop ro.product.cpu.abi")
                        echo "arm64-v8a"
                        exit 0
                        ;;
                    "getprop ro.build.version.sdk")
                        echo "36"
                        exit 0
                        ;;
                    *mktemp*-d*/data/local/tmp/raavu-tests.XXXXXX*)
                        if [ -n "$mktempExtraNoiseLine" ]; then
                            printf '%s\n' "$mktempExtraNoiseLine"
                        fi
                        PATH="${fakeDeviceBin.absolutePath}:${'$'}PATH" sh -c "${'$'}cmd"
                        exit ${'$'}?
                        ;;
                    LD_LIBRARY_PATH=*SyntheticTests-test-runner*)
                        echo "Synthetic runner invoked"
                        exit $runnerExitCode
                        ;;
                    *)
                        exit 0
                        ;;
                esac
            fi
            exit 0
            """.trimIndent() + "\n"
        )
        adb.setExecutable(true)
        return adb
    }

    private fun runScript(
        script: File,
        adb: File,
        extraEnv: Map<String, String> = emptyMap()
    ): Pair<Int, String> {
        val pb = ProcessBuilder("bash", script.absolutePath)
        pb.environment().apply {
            remove("ANDROID_SERIAL")
            put("ADB", adb.absolutePath)
            putAll(extraEnv)
        }
        pb.redirectErrorStream(true)
        val proc = pb.start()
        val output = proc.inputStream.bufferedReader().readText()
        return proc.waitFor() to output
    }

    private fun buildSyntheticRepoAndToolchain(): Pair<File, Map<String, String>> {
        val repoRoot = tempFolder.newFolder("synth-repo-${System.nanoTime()}")
        val scriptsDir = File(repoRoot, "android/scripts").apply { mkdirs() }
        val scriptCopy = File(scriptsDir, "run-swift-tests-on-emulator.sh")
        repoScriptFile().copyTo(scriptCopy, overwrite = true)
        scriptCopy.setExecutable(true)

        val stubFetchSqlite = File(scriptsDir, "fetch-sqlite.sh")
        stubFetchSqlite.writeText("#!/usr/bin/env bash\nexit 0\n")
        stubFetchSqlite.setExecutable(true)

        val stageDirs = listOf(
            "ios/RingKit/Sources/RingScores",
            "ios/RingKit/Tests/Golden",
            "ios/RingKit/Tests/RingGuardTests/Golden",
            "ios/RingKit/Tests/RingDecodeTests/Golden",
            "ios/RingKit/Tests/RingScoresTests/Golden",
            "ios/RingKit/Tests/RingKitTests/Golden",
            "ios/RingDiaryCore/Tests/RingDiaryCoreTests/Fixtures",
            "android/engine"
        )
        for (rel in stageDirs) {
            File(repoRoot, rel).mkdirs()
        }

        val fakeHome = tempFolder.newFolder("fake-home-${System.nanoTime()}")
        val sdkBundle = File(
            fakeHome,
            ".swiftpm/swift-sdks/swift-6.4.4-RELEASE_android.artifactbundle/swift-android"
        )
        File(sdkBundle, "ndk-sysroot/usr/lib/aarch64-linux-android").apply { mkdirs() }
            .resolve("libc++_shared.so").writeBytes(ByteArray(4))
        File(sdkBundle, "swift-resources/usr/lib/swift-aarch64/android").apply { mkdirs() }
            .resolve("libswiftCore.so").writeBytes(ByteArray(4))

        val fakeBinDir = tempFolder.newFolder("fake-swift-bin-${System.nanoTime()}")
        File(fakeBinDir, "libSyntheticTests.so").writeBytes(ByteArray(4))
        File(fakeBinDir, "SyntheticTests-test-runner").apply {
            writeText("#!/bin/sh\nexit 0\n")
            setExecutable(true)
        }

        val fakeSwiftly = File(tempFolder.newFolder("fake-swiftly-${System.nanoTime()}"), "swiftly")
        fakeSwiftly.writeText(
            """
            #!/usr/bin/env bash
            for arg in "$@"; do
                if [ "${'$'}arg" = "--show-bin-path" ]; then
                    echo "${fakeBinDir.absolutePath}"
                    exit 0
                fi
            done
            exit 0
            """.trimIndent() + "\n"
        )
        fakeSwiftly.setExecutable(true)

        return scriptCopy to mapOf(
            "HOME" to fakeHome.absolutePath,
            "SWIFTLY_BIN" to fakeSwiftly.absolutePath
        )
    }

    @Test
    fun refusesNonEmulatorSerialBeforeAnyDeviceCommand() {
        val log = tempFolder.newFile("adb-non-emu.log")
        val adb = makeFakeAdb(log, "synthetic-phone-1\tdevice\nemulator-5554\tdevice")

        val (rc, out) = runScript(
            repoScriptFile(),
            adb,
            mapOf("ANDROID_SERIAL" to "synthetic-phone-1")
        )
        assertNotEquals("Non-emulator ANDROID_SERIAL must be rejected", 0, rc)
        assertTrue("Expected emulator-<number> rejection message: $out", out.contains("emulator-<number>"))

        val calls = log.readLines().filter { it.isNotBlank() }
        assertEquals("Only `adb devices` may run before rejecting a non-emulator serial: $calls", listOf("devices"), calls)
    }

    @Test
    fun refusesUnconnectedEmulatorSerialBeforeAnyDeviceCommand() {
        val log = tempFolder.newFile("adb-unconnected.log")
        val adb = makeFakeAdb(log, "emulator-5554\tdevice")

        val (rc, out) = runScript(
            repoScriptFile(),
            adb,
            mapOf("ANDROID_SERIAL" to "emulator-9999")
        )
        assertNotEquals("Unconnected ANDROID_SERIAL must be rejected", 0, rc)
        assertTrue("Expected connected list rejection message: $out", out.contains("not in connected emulator list"))

        val calls = log.readLines().filter { it.isNotBlank() }
        assertEquals("Only `adb devices` may run before rejecting an unconnected serial: $calls", listOf("devices"), calls)
    }

    @Test
    fun refusesDeviceWithoutQemuPropertiesBeforeStagingOrRm() {
        val log = tempFolder.newFile("adb-not-qemu.log")
        val adb = makeFakeAdb(
            log,
            devicesOutput = "emulator-5554\tdevice",
            kernelQemu = "0",
            bootQemu = "0"
        )

        val (rc, out) = runScript(
            repoScriptFile(),
            adb,
            mapOf("ANDROID_SERIAL" to "emulator-5554")
        )
        assertNotEquals("Device without ro.kernel.qemu=1 / ro.boot.qemu=1 must be rejected", 0, rc)
        assertTrue("Expected qemu confirmation failure: $out", out.contains("did not confirm it is an emulator"))

        val calls = log.readLines().filter { it.isNotBlank() }
        assertEquals(
            "Expected only devices + qemu getprop checks before refusal: $calls",
            listOf(
                "devices",
                "-s emulator-5554 shell getprop ro.kernel.qemu",
                "-s emulator-5554 shell getprop ro.boot.qemu"
            ),
            calls
        )
        assertFalse("Must never run rm when device is not a confirmed emulator", calls.any { it.contains("rm ") })
    }

    @Test
    fun validEmulatorUsesPerRunTempDirAndDeletesOnlyThatDirOnExitAndFailure() {
        val perRunDir = "/data/local/tmp/raavu-tests.run42"

        // Pass case
        val passLog = tempFolder.newFile("adb-pass.log")
        val passAdb = makeFakeAdb(
            passLog,
            devicesOutput = "emulator-5554\tdevice",
            kernelQemu = "0",
            bootQemu = "1",
            mktempPath = perRunDir,
            runnerExitCode = 0
        )
        val (scriptCopy, env) = buildSyntheticRepoAndToolchain()
        val (rcPass, outPass) = runScript(scriptCopy, passAdb, env + ("ANDROID_SERIAL" to "emulator-5554"))
        assertEquals("Expected synthetic emulator test run to succeed: $outPass", 0, rcPass)

        val passCalls = passLog.readLines().filter { it.isNotBlank() }
        assertTrue(
            "Expected mktemp per-run directory creation: $passCalls",
            passCalls.any { it == "remote-mktemp $perRunDir" }
        )
        val rmCalls = passCalls.filter { it.contains("rm -rf") }
        assertEquals(
            "Expected exit trap to delete ONLY the per-run directory: $rmCalls",
            listOf("-s emulator-5554 shell rm -rf '$perRunDir'"),
            rmCalls
        )
        assertFalse(
            "Must never delete the shared fixed /data/local/tmp/raavu-tests path",
            passCalls.any { it.endsWith("/data/local/tmp/raavu-tests") || it.contains("/data/local/tmp/raavu-tests'") }
        )

        // Failure case: chmod succeeds and ONLY the actual LD_LIBRARY_PATH runner invocation fails.
        // Script must record the runner failure across all 3 packages, exit non-zero, and clean up ONCE.
        val failLog = tempFolder.newFile("adb-fail.log")
        val failAdb = makeFakeAdb(
            failLog,
            devicesOutput = "emulator-5554\tdevice",
            kernelQemu = "1",
            bootQemu = "0",
            mktempPath = "/data/local/tmp/raavu-tests.fail99",
            runnerExitCode = 1
        )
        val (rcFail, outFail) = runScript(scriptCopy, failAdb, env + ("ANDROID_SERIAL" to "emulator-5554"))
        assertNotEquals("Expected failure when test runner exits non-zero", 0, rcFail)
        assertTrue(
            "Expected overall failure banner after runner failure: $outFail",
            outFail.contains("ONE OR MORE ANDROID SWIFT TEST SUITES FAILED")
        )
        val failCalls = failLog.readLines().filter { it.isNotBlank() }
        val runnerInvocations = failCalls.filter { it.contains("LD_LIBRARY_PATH=") && it.contains("SyntheticTests-test-runner") }
        assertEquals(
            "Expected all 3 packages to reach the actual runner invocation (not abort on chmod): $runnerInvocations",
            3,
            runnerInvocations.size
        )
        val failRmCalls = failCalls.filter { it.contains("rm -rf") }
        assertEquals(
            "Expected exit trap on failure to delete ONLY its per-run directory once: $failRmCalls",
            listOf("-s emulator-5554 shell rm -rf '/data/local/tmp/raavu-tests.fail99'"),
            failRmCalls
        )
    }

    @Test
    fun stopsImmediatelyAndCleansUpOnceOnTermSignal() {
        val termDir = "/data/local/tmp/raavu-tests.term77"
        val termLog = tempFolder.newFile("adb-term.log")
        val termAdb = makeFakeAdb(
            termLog,
            devicesOutput = "emulator-5554\tdevice",
            kernelQemu = "0",
            bootQemu = "1",
            mktempPath = termDir,
            runnerExitCode = 0,
            sendTermOnPushTarget = "libc++_shared.so"
        )
        val (scriptCopy, env) = buildSyntheticRepoAndToolchain()
        val (rc, _) = runScript(scriptCopy, termAdb, env + ("ANDROID_SERIAL" to "emulator-5554"))
        assertEquals("Expected script to exit with 143 on SIGTERM", 143, rc)

        val calls = termLog.readLines().filter { it.isNotBlank() }
        assertFalse(
            "Script must stop immediately on SIGTERM without running any tests: $calls",
            calls.any { it.contains("SyntheticTests-test-runner") }
        )
        assertFalse(
            "Script must stop immediately on SIGTERM without pushing later Swift runtime libs: $calls",
            calls.any { it.contains("libswiftCore.so") }
        )
        val rmCalls = calls.filter { it.contains("rm -rf") }
        assertEquals(
            "Expected SIGTERM handler + EXIT trap to clean up the per-run directory exactly once: $rmCalls",
            listOf("-s emulator-5554 shell rm -rf '$termDir'"),
            rmCalls
        )
    }

    @Test
    fun removesRefusedMktempDirectoryViaRmdir() {
        val (scriptCopy, env) = buildSyntheticRepoAndToolchain()

        // 1. Remote mktemp returns a refused name containing '+'; remote shell must rmdir it and fail.
        val badName = "/data/local/tmp/raavu-tests.bad+dir"
        val badLog = tempFolder.newFile("adb-bad-mktemp.log")
        val badAdb = makeFakeAdb(
            badLog,
            devicesOutput = "emulator-5554\tdevice",
            kernelQemu = "0",
            bootQemu = "1",
            mktempPath = badName
        )
        val (rcBad, outBad) = runScript(scriptCopy, badAdb, env + ("ANDROID_SERIAL" to "emulator-5554"))
        assertNotEquals("Expected non-zero exit when mktemp returns refused path: $outBad", 0, rcBad)
        val badCalls = badLog.readLines().filter { it.isNotBlank() }
        assertTrue(
            "Expected refused mktemp directory to be removed via rmdir: $badCalls",
            badCalls.contains("remote-rmdir $badName")
        )
        assertFalse("Must never run rm -rf on a refused path: $badCalls", badCalls.any { it.contains("rm -rf") })

        // 2. adb stdout contains extra noise line alongside valid mktemp directory; host must rmdir the directory and fail.
        val noisyDir = "/data/local/tmp/raavu-tests.noisy9"
        val noiseLog = tempFolder.newFile("adb-noise-mktemp.log")
        val noiseAdb = makeFakeAdb(
            noiseLog,
            devicesOutput = "emulator-5554\tdevice",
            kernelQemu = "0",
            bootQemu = "1",
            mktempPath = noisyDir,
            mktempExtraNoiseLine = "WARNING: stray adb message"
        )
        val (rcNoise, outNoise) = runScript(scriptCopy, noiseAdb, env + ("ANDROID_SERIAL" to "emulator-5554"))
        assertNotEquals("Expected non-zero exit when adb adds stray stdout noise: $outNoise", 0, rcNoise)
        val noiseCalls = noiseLog.readLines().filter { it.isNotBlank() }
        assertTrue(
            "Expected host refusal path to rmdir the created directory '$noisyDir': $noiseCalls",
            noiseCalls.contains("-s emulator-5554 shell rmdir '$noisyDir'")
        )
    }
}
