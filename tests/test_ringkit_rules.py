"""Source rules for RingKit (ios/RingKit) that Swift's compiler cannot check by itself.

- The encoder stays inside the package: RingCommand.encoded() and EncodedCommand are `package`, and
  only RingGuard calls encoded(), so app code can get bytes to write only through
  PacketGuard.prepare (the guard's mode, clock and history checks).
- Every write the facade makes runs under the no-deletes guard.
- RingStore has no second copy of store.day_metrics: its one port is RingScores' DayMetrics.compute.
"""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RINGKIT = ROOT / "ios" / "RingKit"
SOURCES = RINGKIT / "Sources"


def _swift(path: Path) -> str:
    """Swift source without // comments, so documentation never counts as code."""
    return "\n".join(line.split("//", 1)[0] for line in path.read_text().splitlines())


def test_encoder_is_not_public():
    text = _swift(SOURCES / "RingProtocol" / "RingCommand.swift")
    assert re.search(r"\bpackage\s+func\s+encoded\s*\(", text)
    assert re.search(r"\bpackage\s+struct\s+EncodedCommand\b", text)
    assert not re.search(r"\b(public|open)\s+(func\s+encoded|struct\s+EncodedCommand)\b", text)
    # No member of EncodedCommand is public either.
    body = text[text.index("struct EncodedCommand"):]
    assert not re.search(r"\b(public|open)\b", body)


def test_only_the_guard_calls_the_encoder():
    callers = sorted(str(p.relative_to(SOURCES)) for p in SOURCES.rglob("*.swift")
                     if re.search(r"\.encoded\s*\(", _swift(p)))
    assert callers == ["RingGuard/GuardedWrite.swift"]


def test_no_public_api_hands_out_encoded_commands():
    for path in SOURCES.rglob("*.swift"):
        for line in _swift(path).splitlines():
            if re.search(r"\b(public|open)\b", line):
                assert "EncodedCommand" not in line, f"{path.relative_to(SOURCES)}: {line.strip()}"


def test_facade_writes_run_under_no_deletes():
    text = _swift(SOURCES / "RingKit" / "RingHistory.swift")
    record = text[text.index("public func record(label: String"):]
    record = record[:record.index("\n    }\n")]
    assert "database.withNoDeletes" in record
    session = _swift(SOURCES / "RingKit" / "SyncSession.swift")
    assert "database.withNoDeletes" in session


def test_store_has_no_second_day_metrics():
    text = "\n".join(_swift(p) for p in (SOURCES / "RingStore").glob("*.swift"))
    assert not re.search(r"\bfunc\s+dayMetrics\b", text)
    assert not re.search(r"\bstruct\s+DayMetrics\b", text)


# ---------------------------------------------------------------- RingSync (the phone's sync engine)

RINGSYNC = SOURCES / "RingSync"
CB_LINK = RINGSYNC / "CoreBluetoothLink.swift"


def _all_swift(*roots: Path):
    for root in roots:
        yield from sorted(root.rglob("*.swift"))


def test_ringsync_writes_only_guarded_requests_through_one_call():
    # One writeValue call in all Swift code, in the CoreBluetooth link, writing a GuardedWrite's bytes.
    callers = [p for p in _all_swift(RINGKIT, ROOT / "ios" / "RingDiary") if "writeValue(" in _swift(p)]
    assert callers == [CB_LINK]
    text = _swift(CB_LINK)
    assert text.count("writeValue(") == 1
    assert "peripheral.writeValue(Data(request.bytes)" in text
    assert re.search(r"func write\(_ request: GuardedWrite, onlyIf check: @escaping @Sendable \(\) -> Bool\)", text)
    # The last check (the ring's date, for the clock set) is asked right before the bytes go out, after every
    # wait (issue 191): in the closure that writes, with nothing that waits in between.
    last = text[text.index("guard check() else {"):text.index("peripheral.writeValue(")]
    assert "await" not in last and "perform(" not in last and text.count("check()") == 1
    # The link protocol's write takes a GuardedWrite and nothing else.
    link = _swift(RINGSYNC / "RingLink.swift")
    assert re.search(r"func write\(_ request: GuardedWrite, onlyIf check: .*\) async throws -> Bool", link)
    assert not re.search(r"func write\([^)]*(\[UInt8\]|Data)", link)


def test_ringsync_discovers_only_the_uart_and_v2_services():
    text = _swift(CB_LINK)
    assert "discoverServices(nil)" not in text.replace(" ", "")
    calls = re.findall(r"discoverServices\(([^)]*)\)", text)
    assert calls == ["Self.serviceUUIDs"]
    assert re.search(r"serviceUUIDs = \[CBUUID\(string: RingBLE\.uartService\), CBUUID\(string: RingBLE\.v2Service\)\]",
                     text)
    for call in re.findall(r"discoverCharacteristics\(([^,]*),", text):
        assert call == "wanted"
    # Nothing is ever read from the ring, so no encrypted characteristic can be read.
    assert "readValue(" not in text
    # No pairing-related connect options: connect is called with no options at all.
    assert re.findall(r"\.connect\(([^)]*)\)", text) == ["peripheral, options: nil"]
    for word in ("Pairing", "Bond", "EnableTransportBridging", "RequiresANCS"):
        assert word not in text


def test_ringsync_uses_the_systems_pairing_without_asking_for_it():
    # The ring pairs with the phone by itself, and the link syncs through the connection iOS keeps. It
    # finds that connection only by asking for peripherals with the UART service, never asks for a
    # pairing, and never touches the HID service (0x1812) the ring also offers.
    text = _swift(CB_LINK)
    calls = re.findall(r"retrieveConnectedPeripherals\(([^)]*)\)", text)
    assert calls == ["withServices: [Self.uartServiceUUID]"]
    assert re.search(r"uartServiceUUID = CBUUID\(string: RingBLE\.uartService\)", text)
    for word in ("1812", "HID", "pair(", "Pair(", "Bonding", "RequiresEncryption"):
        assert word not in text, word
    # Pairing and bonding APIs do not exist in any RingSync file or the app, and nothing reads a
    # characteristic. (The ring's signal strength is read in one place only, for Ring nearby:
    # test_signal_strength_is_read_in_one_place_and_only_for_ring_nearby.)
    for path in _all_swift(RINGSYNC, ROOT / "ios" / "RingDiary"):
        code = _swift(path)
        for word in ("CBConnectPeripheralOptionEnableTransportBridgingKey", "CBConnectPeripheralOptionRequiresANCS",
                     "ASAccessorySession", "readValue("):
            assert word not in code, f"{path.relative_to(ROOT)}: {word}"


def test_corebluetooth_is_apple_only():
    for path in _all_swift(RINGSYNC):
        text = path.read_text()
        if "CoreBluetooth" in _swift(path):
            assert path == CB_LINK
            assert text.splitlines()[[i for i, l in enumerate(text.splitlines())
                                      if l.startswith("#if")][0]] == "#if canImport(CoreBluetooth)"
            assert text.rstrip().endswith("#endif")


def test_the_phone_keeps_every_temperature_frame():
    # The R09 answers the temperature request with one V2 frame per day, days_ago 02, 01, 00
    # (docs/PROTOCOL.md 7.2). The reply rule must not end on the first frame, the fake ring answers
    # like the R09, and the quiet gap that ends a reply missing its last frame stays short.
    completion = _swift(SOURCES / "RingProtocol" / "Completion.swift")
    assert re.search(r"case \.temperature: return \.bigDataDayFrames\(type\)", completion)
    assert re.search(r"case \.sleep, \.spo2: return \.bigDataFrame\(type\)", completion)
    fake = _swift(RINGSYNC / "FakeRing.swift")
    assert "[2, 1, 0].map { temperatureFrame(daysAgo: $0, midnights: midnights) }" in fake
    timeouts = _swift(RINGSYNC / "SyncTypes.swift")
    gap = int(re.search(r"bigDataFrameGap: Duration = \.seconds\((\d+)\)", timeouts).group(1))
    stall = int(re.search(r"stall: Duration = \.seconds\((\d+)\)", timeouts).group(1))
    overall = int(re.search(r"bigDataRequest: Duration = \.seconds\((\d+)\)", timeouts).group(1))
    assert 0 < gap <= stall and gap * 10 <= overall
    # A corrupt frame in the middle does not end the reply (the ring is still sending), and a reply that
    # ended on its quiet gap drains late frames into its own batch, like a stall.
    assert "if !onePerDay { return fail(failure) }" in completion
    engine = _swift(RINGSYNC / "SyncEngine.swift")
    assert "status == .timedOut || status == .stalled || endedOnQuiet" in engine
    # Only receiving changed: the request is still the one PROTOCOL.md lists.
    big = _swift(SOURCES / "RingProtocol" / "BigData.swift")
    assert "case .temperature: return [0x02]" in big
    assert "| Temperature | `BC 25 01 00 3E 81 02` |" in (ROOT / "docs" / "PROTOCOL.md").read_text()


def test_ringsync_engine_is_written_against_the_guard():
    engine = _swift(RINGSYNC / "SyncEngine.swift")
    assert "PacketGuard.prepare(" in engine
    assert "syncSessionAsync" in engine
    # The engine never builds packets itself.
    assert "RingChecksum" not in engine and "crc16Modbus" not in engine


def test_no_network_code_in_the_phone_code():
    for path in _all_swift(RINGKIT, ROOT / "ios" / "RingDiary", ROOT / "ios" / "RingDiaryCore"):
        text = _swift(path)
        for word in ("URLSession", "import Network", "NWConnection", "URLRequest"):
            assert word not in text, f"{path.relative_to(ROOT)}: {word}"


def test_no_device_identifiers_in_ringkit():
    mac = re.compile(r"\b[0-9A-Fa-f]{2}([:-])(?:[0-9A-Fa-f]{2}\1){4}[0-9A-Fa-f]{2}\b")
    ring_name = re.compile(r"R09_[0-9A-Fa-f]{4}")
    for path in _all_swift(RINGKIT):
        text = path.read_text()
        assert not mac.search(text), f"{path.relative_to(ROOT)}: looks like a device address"
        assert not ring_name.search(text), f"{path.relative_to(ROOT)}: looks like a ring name"
        assert "/Users/" not in text


# ---------------------------------------------------------------- the phone's dashboard

APP_DIR = ROOT / "ios" / "RingDiary" / "RingDiary"


def test_every_chart_in_the_app_has_a_voiceover_summary_and_a_caption():
    # "Every number says why": each Swift Charts chart carries a VoiceOver label and value, and a
    # one-line plain caption follows it.
    found = 0
    for path in sorted(APP_DIR.glob("*.swift")):
        code = _swift(path)
        starts = [m.start() for m in re.finditer(r"(?<![\w.])Chart\s*(\(|\{)", code)]
        for k, at in enumerate(starts):
            chunk = code[at:starts[k + 1] if k + 1 < len(starts) else len(code)]
            name = f"{path.name} chart {k + 1}"
            assert ".accessibilityLabel(" in chunk, name
            assert ".accessibilityValue(" in chunk, name
            assert "ChartCaption(" in chunk, name
            found += 1
    assert found >= 10


def test_only_the_phone_store_touches_the_ring_history():
    # The dashboard's reads run on PhoneRingStore's actor, off the main thread; views and models get
    # plain values from it.
    users = sorted(p.name for p in APP_DIR.glob("*.swift") if re.search(r"\bRingHistory\b|\bhistory\.", _swift(p)))
    assert users == ["PhoneRingStore.swift"]


def test_the_dashboard_reads_never_write():
    text = _swift(APP_DIR / "PhoneRingStore.swift")
    section = text[text.index("func dashboardIndex("):]
    section = section[:section.index("final class RunningEngine")]
    for word in ("record(", "recordBattery(", "importMacBackup(", "withNoDeletes", "syncSession", "execute("):
        assert word not in section, word
    facade = _swift(SOURCES / "RingKit" / "RingHistory.swift")
    reads = facade[facade.index("public func dashboardDays"):facade.index("public func hasReadings")]
    for word in ("record(", "addBattery(", "upsert", "withNoDeletes", "execute("):
        assert word not in reads, word


def test_the_dashboard_charts_use_the_rings_clock():
    # Chart times are the ring's wall clock read as UTC (DashboardDates), never converted through the
    # phone's time zone: on the spring-forward night 02:xx readings would land on top of 03:xx. So the
    # chart code never asks for the phone's own calendar, and every date axis formats in UTC.
    data = _swift(APP_DIR / "DashboardData.swift")
    assert "PhoneRingStore.date(" not in data
    assert "Calendar.current" not in data
    # The chart and axis code: the cards, the shared axes in the design system, and Trends.
    strides = 0
    for name in ("DashboardCards.swift", "DesignSystem.swift", "TrendsScreen.swift"):
        code = _swift(APP_DIR / name)
        assert "Calendar.current" not in code, name
        assert ".dateTime" not in code, name
        assert "unit: .hour" not in code and "unit: .day" not in code, name
        # Hour marks come from a stride or from NightAxis.lines/labels; each names the ring's calendar.
        for m in re.finditer(r"\.stride\(by:[^)]*\)|NightAxis\.(?:lines|labels)\([^)]*\)", code):
            strides += 1
            assert "calendar: DashboardDates.calendar" in m.group(0), (name, m.group(0))
    assert strides > 0   # clockAxis is still found, so the check above is not empty


def test_through_the_day_shows_the_days_own_readings():
    # The same rows as the Mac's dayChart: only readings dated on the chosen day.
    data = _swift(APP_DIR / "DashboardData.swift")
    assert "$0.time.ringDay == day" in data
    cards = _swift(APP_DIR / "DashboardCards.swift")
    assert "18:00 the evening before" not in cards
    assert "No daytime readings for this day." in cards


# ---------------------------------------------------------------- RingHealth and the Apple Health export

def test_ring_db_schema_unchanged_by_health():
    # ring.db gains no table for Health, and no existing module reaches RingHealth: it is its own product,
    # outside the RingKit umbrella.
    assert "health" not in (SOURCES / "RingStore" / "Schema.swift").read_text().lower()
    for path in _all_swift(SOURCES):
        if path.parent.name != "RingHealth":
            assert "RingHealth" not in _swift(path), path.relative_to(ROOT)
    assert "RingHealth" not in _swift(SOURCES / "RingKit" / "RingKit.swift")
    package = _swift(RINGKIT / "Package.swift")
    assert '.target(name: "RingHealth", dependencies: ["RingStore", "RingTime"])' in package
    assert '.library(name: "RingHealth", targets: ["RingHealth"])' in package
    # Named only by its own target, its product, its test target and RingSyncTests (which keeps a sync's
    # clock writes as the app keeps them, through RingClockMemory; issue 191): never by a source module.
    assert package.count('"RingHealth"') == 5
    assert '"RingSync", "RingKit", "RingGuard", "RingProtocol", "RingStore", "RingTime", "RingHealth",' in package


HEALTH_WRITER = APP_DIR / "HealthKitWriter.swift"
HEALTH_EXPORT = APP_DIR / "HealthExport.swift"
HEALTH_RUNNER = APP_DIR / "HealthExportRunner.swift"
HEALTH_GATE = SOURCES / "RingHealth" / "ForegroundOnlyWriter.swift"
HEALTH_SECTION = APP_DIR / "HealthSection.swift"


def test_only_the_health_writer_imports_healthkit():
    # One file talks to HealthKit: HealthKitWriter. The rest of the app gets plain values from RingHealth and
    # RingDiaryCore, and no other file names a HealthKit type.
    importers = sorted(p for p in _all_swift(ROOT / "ios") if re.search(r"^\s*import\s+HealthKit\b", _swift(p), re.M))
    assert importers == [HEALTH_WRITER]
    for path in _all_swift(ROOT / "ios"):
        if path != HEALTH_WRITER:
            assert not re.search(r"\bHK[A-Z]\w*", _swift(path)), path.relative_to(ROOT)
    # The import links the framework by itself: the project file names no HealthKit framework.
    assert "HealthKit" not in (ROOT / "ios" / "RingDiary" / "RingDiary.xcodeproj" / "project.pbxproj").read_text()


def test_health_export_reads_nothing_and_writes_two_types():
    code = _swift(HEALTH_WRITER)
    # Write access to steps and sleep; read access to nothing.
    assert re.findall(r"requestAuthorization\(([^)]*)\)", code) == ["toShare: [stepType, sleepType], read: []"]
    assert re.findall(r"\blet (stepType|sleepType) = (.*)", code) == [
        ("stepType", "HKQuantityType(.stepCount)"), ("sleepType", "HKCategoryType(.sleepAnalysis)")]
    # The only data types anywhere in the file are those two.
    assert sorted(re.findall(r"HK\w*Type\((\.\w+)\)", code)) == [".sleepAnalysis", ".stepCount"]
    for word in ("TypeIdentifier", "forIdentifier", "HKObjectType.", "HKSeriesType", "HKCorrelationType",
                 "HKWorkoutType", "HKCharacteristicType"):
        assert word not in code, word
    # No query of any kind runs, and nothing is delivered in the background.
    for word in ("HKSampleQuery", "HKStatisticsQuery", "HKStatisticsCollectionQuery", "HKAnchoredObjectQuery",
                 "HKObserverQuery", "HKSourceQuery", "HKActivitySummaryQuery", "HKQueryDescriptor", "Descriptor",
                 ".execute(", "enableBackgroundDelivery", "HKQueryAnchor"):
        assert word not in code, word
    # HKQuery appears only to build the two delete predicates.
    assert sorted(re.findall(r"HKQuery\.(\w+)\(", code)) == ["predicateForObjects", "predicateForObjects"]
    # Sleep only as in bed, awake and the three stages; never "asleep" or "asleep, unspecified".
    assert "asleepUnspecified" not in code and not re.search(r"\.asleep\b", code)
    for value in ("inBed", "awake", "asleepCore", "asleepDeep", "asleepREM"):
        assert f"return .{value}" in code, value
    # Each sample carries its sync identifier and version, and the time zone only when the night has one.
    for key in ("HKMetadataKeySyncIdentifier: sample.syncID", "HKMetadataKeySyncVersion: NSNumber(value: sample.version)",
                "if let zone = sample.timeZoneID { metadata[HKMetadataKeyTimeZone] = zone }"):
        assert key in code, key
    # The fixed device: name, maker and model only.
    assert re.search(r"HKDevice\(name: HealthDevice\.name, manufacturer: HealthDevice\.manufacturer,\s*"
                     r"model: HealthDevice\.model, hardwareVersion: nil, firmwareVersion: nil,\s*"
                     r"softwareVersion: nil, localIdentifier: nil, udiDeviceIdentifier: nil\)", code)


def test_health_export_runs_only_in_the_foreground():
    export = _swift(HEALTH_EXPORT)
    # Every trigger goes through the policy with the app's state and whether the phone is unlocked.
    assert "isProtectedDataAvailable" in export
    assert re.search(r"appActive: app\.applicationState == \.active,", export)
    assert re.search(r"protectedDataAvailable: app\.isProtectedDataAvailable,", export)
    assert export.count("HealthExportPolicy.mayRun(") == 1
    # The queue asks the policy for every trigger and for the triggers kept during a job, and the store
    # counts as busy while a sync runs or while it is not open.
    assert "if queue.trigger(trigger, mayRun: mayRun) { startRun() }" in export
    assert "switch queue.workEnded(mayRun: mayRun) {" in export
    assert "storeBusy: ring.isSyncing || ring.dashboardStore == nil," in export
    assert "switchOn: healthSwitch.on, healthAvailable: available," in export
    # And the writer checks the same before every call to Health: the removal's deletes need the app in
    # the foreground; a run's saves and deletes need that and the switch still on (changed in part 3b).
    def body(code: str, head: str) -> str:
        start = code.index(head)
        return code[start:code.index("\n    }\n", start) + len("\n    }\n")]
    assert body(export, "    private static func inForeground() -> Bool {\n") == (
        "    private static func inForeground() -> Bool {\n"
        "        let app = UIApplication.shared\n"
        "        return app.applicationState == .active && app.isProtectedDataAvailable\n"
        "    }\n")
    assert body(export, "    private func mayWrite() -> Bool {\n") == (
        "    private func mayWrite() -> Bool {\n"
        "        Self.inForeground() && healthSwitch.on\n"
        "    }\n")
    assert ("        let gated = ForegroundOnlyWriter(base: writer,\n"
            "                                         mayCall: { await MainActor.run { HealthExportModel.inForeground() } },\n"
            "                                         mayWrite: { await MainActor.run { HealthExportModel.shared.mayWrite() } },\n"
            "                                         isKindEnabled: { HealthExportModel.isKindEnabled($0) })\n"
            "        let made = HealthExportRunner(writer: gated, ledgerURL: url)\n") in export
    assert export.count("ForegroundOnlyWriter(") == 1 and export.count("HealthExportRunner(writer:") == 1
    runner = _swift(HEALTH_RUNNER)
    assert "HealthExporter.run(rows: rows, ledger: ledger, writer: writer," in runner
    assert "HealthExporter.removeAll(ledger: ledger, writer: writer.forRemoval," in runner
    gate = _swift(HEALTH_GATE)
    assert body(gate, "    public func save(_ samples: [HealthSample]) async throws {\n") == (
        "    public func save(_ samples: [HealthSample]) async throws {\n"
        "        guard await mayWrite() else { throw NotInForeground() }\n"
        "        guard Set(samples.map(\\.kind)).allSatisfy(isKindEnabled) else { throw KindDisabled() }\n"
        "        try await base.save(samples)\n"
        "    }\n")
    assert body(gate, "    public func delete(syncIDs: [String], kind: HealthKind) async throws -> Int {\n") == (
        "    public func delete(syncIDs: [String], kind: HealthKind) async throws -> Int {\n"
        "        guard await mayWrite() else { throw NotInForeground() }\n"
        "        guard isKindEnabled(kind) else { throw KindDisabled() }\n"
        "        return try await base.delete(syncIDs: syncIDs, kind: kind)\n"
        "    }\n")
    assert body(gate, "    public func deleteAllFromThisApp(_ kind: HealthKind, knownIDs: [String]) async throws -> Int {\n") == (
        "    public func deleteAllFromThisApp(_ kind: HealthKind, knownIDs: [String]) async throws -> Int {\n"
        "        guard await mayCall() else { throw NotInForeground() }\n"
        "        return try await base.deleteAllFromThisApp(kind, knownIDs: knownIDs)\n"
        "    }\n")
    assert gate.count("guard await mayWrite() else { throw NotInForeground() }") == 2
    assert gate.count("guard await mayCall() else { throw NotInForeground() }") == 1
    # No background time is asked for, no background task and no background delivery.
    for path in (HEALTH_WRITER, HEALTH_EXPORT, HEALTH_RUNNER, HEALTH_GATE, HEALTH_SECTION):
        code = _swift(path)
        for word in ("beginBackgroundTask", "BGTaskScheduler", "backgroundTask(", "BGProcessingTask",
                     "enableBackgroundDelivery", "UIBackgroundTaskIdentifier", "BackgroundGrace"):
            assert word not in code, f"{path.name}: {word}"
    users = sorted(p.name for p in APP_DIR.glob("*.swift") if "beginBackgroundTask" in _swift(p))
    # The sync and the gesture test, as before, and the home screen widget's short "Ring summary" after a sync.
    assert users == ["BackgroundGrace.swift", "RingSyncModel.swift"]
    # BackgroundGrace hands background time to whoever calls it: only the sync's end asks for it.
    graces = sorted(p.name for p in (ROOT / "ios" / "RingDiary").rglob("*.swift")
                    if "BackgroundGrace.begin(" in _swift(p))
    assert graces == ["RingSyncModel.swift"]
    # The triggers: a sync ended, the app became active, an import from the Mac ended. The policy decides.
    sync = _swift(SYNC_MODEL)
    for trigger in (".syncEnded", ".appActive", ".importEnded"):
        assert f"HealthExportModel.shared.trigger({trigger})" in sync, trigger
    callers = sorted(p.name for p in APP_DIR.glob("*.swift") if "HealthExportModel.shared.trigger(" in _swift(p))
    assert callers == ["RingSyncModel.swift"]
    # The export reads the phone's data only through the store's busy-checked read.
    assert "store.healthSource(window:" in runner
    store = _swift(APP_DIR / "PhoneRingStore.swift")
    read = store[store.index("func healthSource(window:"):]
    read = read[:read.index("\n    }\n")]
    assert "guard !syncing else { throw StoreError.busy }" in read
    for word in ("record(", "importMacBackup(", "withNoDeletes", "execute(", "dataChanged("):
        assert word not in read, word


def test_the_app_logs_each_clock_set_with_the_written_wall_second():
    text = _swift(APP_DIR / "PhoneRingStore.swift")
    assert re.search(r"^import RingHealth$", text, re.M)
    # The sync passes on each clock set as it is written and as the ring's answer settles it, with the
    # phone's UTC offset read with that wall second (issue 191); the app keeps it at once.
    assert "onClockWrite: { PhoneRingStore.recordClockWrite($0, before: clockBefore, pin: pin) }" in text
    assert "result.clockWrite" not in text
    # What was kept before the sync: read once, and every callback starts from it.
    assert text.count("let clockBefore = PhoneRingStore.clockMemory(for: pin)\n") == 1
    assert "ringClock: PhoneRingStore.ringClockZone(clockBefore)," in text
    # Every write goes through RingClockMemory (tested in RingHealthTests and, across both callbacks
    # and the next sync, in RingSyncTests), including the pin binding and other-ring flag.
    write = text[text.index("    static func recordClockWrite(_ write: ClockWrite, before: RingClockMemory, pin: RingPin?) {\n"):]
    write = write[:write.index("\n    }\n") + len("\n    }\n")]
    assert write == (
        "    static func recordClockWrite(_ write: ClockWrite, before: RingClockMemory, pin: RingPin?) {\n"
        "        if write.outcome == .sending {\n"
        "            forgetRingZone()\n"
        "            return\n"
        "        }\n"
        "        saveClockMemory(before.applying(wall: write.wall, offset: write.offsetSeconds, kept: write.kept), pin: pin)\n"
        "    }\n"
    )
    load = text[text.index("    static func clockMemory(for pin: RingPin?) -> RingClockMemory {\n"):]
    load = load[:load.index("\n    }\n")]
    assert "d.stringArray(forKey: ClockSetLog.key) ?? []" in load
    assert "day: d.string(forKey: clockDayKey), offsetSeconds: d.object(forKey: clockOffsetKey) as? Int" in load
    assert "zoneOpen: RingZoneBinding.isOpen(for: pin, defaults: d)" in load
    save = text[text.index("    static func saveClockMemory(_ memory: RingClockMemory, pin: RingPin?) {\n"):]
    save = save[:save.index("\n    }\n")]
    assert "d.set(memory.log, forKey: ClockSetLog.key)" in save
    assert "if let day = memory.day { d.set(day, forKey: clockDayKey) } else { d.removeObject(forKey: clockDayKey) }" in save
    assert "if let offset = memory.offsetSeconds { d.set(offset, forKey: clockOffsetKey) }" in save
    assert "else { d.removeObject(forKey: clockOffsetKey) }" in save
    assert 'static let clockOtherRingKey = "ringsync.clock-other-ring"' in text
    assert "anotherRing: d.bool(forKey: clockOtherRingKey)" in load
    assert "if memory.anotherRing { d.set(true, forKey: clockOtherRingKey) }" in save
    assert "else { d.removeObject(forKey: clockOtherRingKey) }" in save
    assert "RingZoneBinding.save(open: memory.zoneOpen, for: pin, defaults: d)" in save
    # The sync gets what is kept as it is; a zone only assumed is never kept.
    zone = text[text.index("    static func ringClockZone(_ memory: RingClockMemory) -> RingClockZone {\n"):]
    zone = zone[:zone.index("\n    }\n")]
    assert "RingClockZone(ringOffsetSeconds: memory.ringOffsetSeconds, phoneNow:" in zone
    assert "saveClockMemory" not in zone
    assert text.count("saveClockMemory(") == 2, "its definition and recordClockWrite"
    assert "return await engine.run(options)\n" in text
    assert 'static let clockDayKey = "ringsync.clock-set-day"' in text
    assert 'static let clockOffsetKey = "ringsync.clock-set-offset"' in text
    assert "let pin = UserDefaultsPinStore().load()" in text
    # An open zone makes the clock due, so the next whole sync settles it.
    assert "if RingZoneBinding.isOpen(for: UserDefaultsPinStore().load()) { return true }" in text
    # Kept whatever any later switch says: nothing in it asks about Health.
    assert "health" not in (write + save).lower().replace("ringhealth", "")
    assert "recordClockSet" not in "".join(_swift(p) for p in APP_DIR.glob("*.swift"))


def test_a_ring_switch_or_forget_opens_the_rings_clock_zone():
    """Issue 191 (Codex on PR 192): the last clock set says nothing about another ring's clock. Switching or
    forgetting a ring opens the zone, and keeps the day, offset and log, which place past readings."""
    model = _swift(APP_DIR / "RingSyncModel.swift")
    reset = model[model.index("    private func resetDeviceSyncState() {"):]
    reset = reset[:reset.index("\n    }\n")]
    assert "PhoneRingStore.forgetRingZone()" in reset
    # The battery card starts again with the other ring, and is read again at once.
    assert "PhoneRingStore.restartBattery()" in reset and "phoneDataVersion += 1" in reset
    # A first pin too: 0.5.2's Forget left the keys behind.
    keep = model[model.index("    private func keep(_ candidate: RingCandidate) {"):]
    keep = keep[:keep.index("trialPins.keep()")]
    assert re.search(r"if pinStore.load\(\) == nil \{\s+PhoneRingStore\.forgetRingZone\(\)\s+"
                     r"PhoneRingStore\.forgetClockSet\(\)\s+\}", keep)
    choose = model[model.index("    func choose(_ candidate: RingCandidate"):]
    choose = choose[:choose.index("\n    }\n")]
    assert "forgetRingZone" not in choose and "forgetClockSet" not in choose
    assert "recordClockWrite" not in choose and "saveClockMemory" not in choose
    text = _swift(APP_DIR / "PhoneRingStore.swift")
    assert "batteryOverview(through: today, now: minute, ringSince: Self.batterySince)" in text
    # The minute of the change counts only with the new ring's own reading in it (RingHistory.batteryStart).
    assert "(minute.adding(minutes: 1) ?? minute).iso, forKey: batterySinceKey" in text
    assert "history.batteryStart(batteryStart, before: batteryBefore)" in text
    assert "static func forgetRingZone() { RingZoneBinding.save(open: true, for: nil) }" in text


# ---------------------------------------------------------------- the gesture test, stage A (reads only)

GESTURE_RUN = RINGSYNC / "GestureTestRun.swift"
GUARD_TYPES = SOURCES / "RingGuard" / "GuardTypes.swift"
APP_ROOT = ROOT / "ios" / "RingDiary"
GESTURE_PAGE = APP_DIR / "GestureTestPage.swift"
SYNC_MODEL = APP_DIR / "RingSyncModel.swift"
# Code that names gesture access at all: the type, an argument or label named `gesture`, a write to the
# field, or a key path to it. Only the guard's own types and the gesture test run may hold such code.
_GESTURE_ACCESS_FORMS = r"\bGestureAccess\b|\bgesture\s*:|\.gesture\s*=[^=]|\\[\w.]*\.gesture\b"
_GESTURE_ACCESS = re.compile(_GESTURE_ACCESS_FORMS)


def test_the_sync_engine_never_sets_gesture_access():
    for name in ("SyncEngine.swift", "SyncTypes.swift"):
        code = _swift(RINGSYNC / name)
        assert not re.search(r"(?i)gesture", code), name
    # The engine's one guard context is built without a gesture argument, so it stays at `.none`.
    engine = _swift(RINGSYNC / "SyncEngine.swift")
    contexts = re.findall(r"GuardContext\(([^)]*)\)", engine)
    assert len(contexts) == 1 and "gesture" not in contexts[0]


def test_only_the_guard_and_the_gesture_test_run_name_gesture_access():
    users = sorted(str(p.relative_to(ROOT)) for p in
                   _all_swift(SOURCES, APP_ROOT, ROOT / "ios" / "RingDiaryCore" / "Sources")
                   if _GESTURE_ACCESS.search(_swift(p)))
    assert users == sorted(str(p.relative_to(ROOT)) for p in (GUARD_TYPES, GESTURE_RUN))
    # In the run, the one use is the read access of its guard context.
    run = _swift(GESTURE_RUN)
    uses = [m.group(0) for m in re.finditer(rf"(?:{_GESTURE_ACCESS_FORMS})[^,)\n]*", run)]
    assert uses == ["gesture: .read"]
    # The guard's own file only declares the type and the field, with the default `.none`, and stores its
    # argument: these are all of its matches, so no other code there can name gesture access.
    types = _swift(GUARD_TYPES)
    assert [m.group(0) for m in _GESTURE_ACCESS.finditer(types)] == [
        "GestureAccess", "gesture:", "GestureAccess", "gesture:", "GestureAccess", ".gesture = "]
    assert "gesture: GestureAccess = .none" in types
    assert re.findall(r"\.gesture\s*=[^=]", types) == [".gesture = "]
    assert "self.gesture = gesture\n" in types
    assert re.findall(r"^\s*case (\w+)", types[types.index("enum GestureAccess"):types.index("struct GuardContext")],
                      re.M) == ["none", "read"]


# ---------------------------------------------------------------- the gesture test page: the build flag

# The gesture test's names in the app: none may be used outside `#if RING_GESTURE_TEST`.
_GESTURE_TEST_NAMES = re.compile(
    r"\b(GestureTestRun|GestureTestResult|GestureTestEnd|GestureTestLog|GestureTestWording|GestureTestPage"
    r"|GestureTestState|GestureTestOutcome|GestureTestStop|GestureTestRead|GestureTestStep|GestureTestPacket"
    r"|RingLinkLock|linkLock|gestureTest"
    r"|gestureTask|runGestureTest|cancelGestureTest|GestureAccess)\b")
_DIRECTIVE = re.compile(r"\s*#(if|elseif|else|endif)\b(.*)")


def _requires_the_flag(condition: str, flag: str) -> bool:
    """Whether an #if condition holds only when the build flag `flag` is set: the flag alone, or joined by &&."""
    if "||" in condition or "!" in condition:
        return False
    return flag in [part.strip().strip("()").strip() for part in condition.split("&&")]


def _flag_blocks(code: str, flag: str):
    """Yields (line number, line, whether the line lies in a branch that needs the build flag `flag`) for each
    code line, following #if/#elseif/#else/#endif nesting. Each open block remembers the condition of the
    branch it is in, so a #else of `#if <flag>` does not count as inside the flag."""
    stack: list[bool] = []
    for number, line in enumerate(code.splitlines(), 1):
        directive = _DIRECTIVE.match(line)
        if directive:
            kind, condition = directive.group(1), directive.group(2).strip()
            if kind == "if":
                stack.append(_requires_the_flag(condition, flag))
            elif kind == "elseif":
                assert stack, f"#elseif without #if at line {number}"
                stack[-1] = _requires_the_flag(condition, flag)
            elif kind == "else":
                assert stack, f"#else without #if at line {number}"
                stack[-1] = False
            else:
                assert stack, f"#endif without #if at line {number}"
                stack.pop()
            yield number, line, None
            continue
        yield number, line, any(stack)
    assert not stack, "an #if is not closed"


def test_the_gesture_test_is_used_only_inside_the_build_flag():
    outside = []
    for path in _all_swift(APP_ROOT):
        for number, line, gated in _flag_blocks(_swift(path), "RING_GESTURE_TEST"):
            if gated is False and _GESTURE_TEST_NAMES.search(line):
                outside.append(f"{path.relative_to(ROOT)}:{number}: {line.strip()}")
    assert outside == []


def test_the_gesture_test_page_is_all_inside_the_build_flag():
    lines = GESTURE_PAGE.read_text().rstrip("\n").splitlines()
    assert lines[0] == "#if RING_GESTURE_TEST"
    assert lines[-1] == "#endif"
    # The #if on the first line is the one the last line closes, and it has no #else or #elseif branch.
    depth = 0
    for number, line in enumerate(_swift(GESTURE_PAGE).splitlines(), 1):
        directive = _DIRECTIVE.match(line)
        if directive and directive.group(1) == "if":
            depth += 1
        elif directive and directive.group(1) in ("else", "elseif"):
            assert depth > 1, f"#{directive.group(1)} of the page's #if at line {number}"
        elif directive and directive.group(1) == "endif":
            depth -= 1
            assert depth > 0 or number == len(lines), f"the first #if is closed at line {number}"


def test_no_committed_build_setting_sets_the_gesture_flag():
    # Local.xcconfig (and Xcode's per-user files) are git-ignored: the flag may be set there for the one
    # test build. Every other file under these folders is committed.
    ignored_names = {"Local.xcconfig"}
    ignored_dirs = {"xcuserdata", "DerivedData"}
    setters = []
    for folder in (APP_ROOT / "RingDiary.xcodeproj", APP_ROOT / "Config", ROOT / ".github"):
        assert folder.is_dir(), folder
        for path in sorted(folder.rglob("*")):
            if not path.is_file() or path.name in ignored_names or path.name.endswith(".xcuserstate"):
                continue
            if ignored_dirs & set(path.relative_to(ROOT).parts):
                continue
            if "RING_GESTURE_TEST" in path.read_text(errors="replace"):
                setters.append(str(path.relative_to(ROOT)))
    assert setters == []


# ---------------------------------------------------------------- the gesture test page: the lock

def _function_body(code: str, name: str) -> tuple[int, int]:
    """The span of `func name(...)`'s body in `code`, from its opening brace to its closing one."""
    found = list(re.finditer(rf"\bfunc {name}\(", code))
    assert len(found) == 1, name
    start = code.index("{", found[0].end())
    depth = 0
    for index in range(start, len(code)):
        if code[index] == "{":
            depth += 1
        elif code[index] == "}":
            depth -= 1
            if depth == 0:
                return start, index + 1
    raise AssertionError(f"no end to {name}")


# The first use of the ring's link or of a sync in a function: making or using the link, starting a sync,
# or arming the pending connect.
_LINK_OR_SYNC = re.compile(r"makeLink\(|\blink\??\.|\.sync\(|\brunSync\(|armPendingConnect\(|\bsyncTask\s*=(?!=)")


def test_every_ring_user_in_the_app_checks_the_gesture_test_lock():
    code = _swift(SYNC_MODEL)
    for name, rule in (("findRing", "mayFindRing"), ("ringCameIntoRange", "mayUsePendingConnect"),
                       ("runSync", "maySync"), ("armIfDue", "mayUsePendingConnect")):
        start, end = _function_body(code, name)
        body = code[start:end]
        guard = re.search(rf"\n#if RING_GESTURE_TEST\n\s*guard linkLock\.{rule} else \{{ return[^}}\n]*\}}\s*\n#endif\n", body)
        assert guard, name
        first_use = _LINK_OR_SYNC.search(body)
        assert first_use, name
        assert guard.end() <= first_use.start(), name
    # The test itself starts only when the lock allows it: its first guard starts with the lock's rule, as
    # a condition of its own.
    start, end = _function_body(code, "runGestureTest")
    first_guard = re.search(r"\bguard\b[^\n]*", code[start:end])
    assert first_guard and re.match(r"guard linkLock\.mayStartGestureTest\s*(,|else\b)", first_guard.group(0))


def test_syncs_and_the_pending_connect_start_only_behind_the_lock():
    # A sync is started only in runSync, the pending connect armed only in armIfDue and a search started only
    # in findRing: the functions that check the lock above.
    code = _swift(SYNC_MODEL)
    for call, owner in ((r"\.sync\(\s*link\s*:", "runSync"), (r"\bsyncTask\s*=\s*Task\b", "runSync"),
                        (r"\barmPendingConnect\(", "armIfDue"), (r"\bscanForCandidates\(", "findRing")):
        start, end = _function_body(code, owner)
        places = [m.start() for m in re.finditer(call, code)]
        assert len(places) == 1 and start < places[0] < end, call
        for path in _all_swift(APP_ROOT):
            if path != SYNC_MODEL:
                assert not re.search(call, _swift(path)), (call, path.name)


def test_the_link_starts_the_pending_connect_only_when_the_app_arms_it_or_bluetooth_comes_on():
    # The link never connects again by itself after a failed or lost connection, which would connect a ring
    # that keeps refusing again and again, past the sync rules: the pending connect starts only from
    # armPendingConnect (which the app calls only in armIfDue) and when Bluetooth comes on.
    code = _swift(CB_LINK)
    allowed = [_function_body(code, name) for name in ("armPendingConnect", "centralManagerDidUpdateState")]
    places = [m.start() for m in re.finditer(r"(?<!func )\bstartPendingConnectIfPossible\(\)", code)]
    assert places
    for place in places:
        assert any(start < place < end for start, end in allowed), code[max(0, place - 300):place]
    # Nor does any other source call central.connect: the link's one connect is startConnect.
    assert len(re.findall(r"\bcentral\.connect\(", code)) == 1
    start, end = _function_body(code, "startConnect")
    assert start < code.index("central.connect(") < end


def test_the_gesture_read_is_the_only_3b_command():
    command = _swift(SOURCES / "RingProtocol" / "RingCommand.swift")
    body = command[command.index("public enum RingCommand"):command.index("public static let daysAgoRange")]
    cases = re.findall(r"^\s*case (\w+)", body, re.M)
    assert [c for c in cases if "gesture" in c.lower()] == ["gestureRead"]
    # 3B is reached only through `.gestureRead`, whose payload is exactly 01 01.
    assert command.count("RingCommandID.gestureSetting") == 1
    assert "case .gestureRead: return RingCommandID.gestureSetting" in command
    assert re.search(r"case \.gestureRead:\s*return \[0x01, 0x01\]", command)
    # No other source spells 3B or 3C out: only the two named constants hold 0x3B.
    literal = re.compile(r"0x3[BbCc]\b")
    holders = sorted(str(p.relative_to(SOURCES)) for p in SOURCES.rglob("*.swift") if literal.search(_swift(p)))
    assert holders == ["RingGuard/PacketGuard.swift", "RingProtocol/RingPacket.swift"]
    for path in holders:
        assert re.findall(r".*0x3[BbCc]\b.*", _swift(SOURCES / path)) == ["    public static let gestureSetting: UInt8 = 0x3B"]
    # The guard keeps 0x3B off its allow-list; only its read passes, through gestureRefusal.
    guard = _swift(SOURCES / "RingGuard" / "PacketGuard.swift")
    allow = guard[guard.index("allowedCommands: Set<UInt8> = ["):]
    allow = allow[:allow.index("]")]
    assert "gestureSetting" not in allow
    # Nothing writes the gesture setting: no write case, and FakeRing answers only the read.
    for path in SOURCES.rglob("*.swift"):
        assert not re.search(r"gestureWrite|GestureTarget|musicTest", _swift(path)), path.name


# ---------------------------------------------------------------- Ring nearby's run (reads only, the held link only)

NEARBY_RUN = RINGSYNC / "NearbyCheckRun.swift"
CORE_SOURCES = ROOT / "ios" / "RingDiaryCore" / "Sources"
NEARBY_RULES = CORE_SOURCES / "RingDiaryCore" / "NearbySignal.swift"


def _braced(code: str, start: int) -> str:
    """The text from `start` to the brace that closes the first `{` after it."""
    depth = 0
    for index in range(code.index("{", start), len(code)):
        if code[index] == "{":
            depth += 1
        elif code[index] == "}":
            depth -= 1
            if depth == 0:
                return code[start:index + 1]
    raise AssertionError("no closing brace")


def test_only_ring_nearbys_run_reads_the_signal():
    # The users of readSignal( among the RingSync sources and the app: the protocol, the phone's link (its one
    # signal-strength read), the fake, and the run. The app never names it.
    users = sorted(p.name for p in _all_swift(SOURCES, APP_ROOT) if re.search(r"\breadSignal\(", _swift(p)))
    assert users == ["CoreBluetoothLink.swift", "FakeRing.swift", "NearbyCheckRun.swift",
                     "PretendRingLink.swift", "RingLink.swift"]
    # The protocol the sync engine takes has neither the signal read nor the held-link connect: they live in
    # two narrower protocols declared after it.
    link = _swift(RINGSYNC / "RingLink.swift")
    core = _braced(link, link.index("public protocol RingLink:"))
    assert "readSignal" not in core and "connectHeldOnly" not in core
    held = _braced(link, link.index("public protocol RingHeldLink: RingLink"))
    assert re.search(r"func connectHeldOnly\(timeout: Duration\) async throws", held)
    assert "readSignal" not in held
    signal = _braced(link, link.index("public protocol RingSignalReading: RingHeldLink"))
    assert re.search(r"func readSignal\(timeout: Duration\) async throws -> Int\?", signal)
    # The sync engine, its types and the gesture test cannot reach either.
    for name in ("SyncEngine.swift", "SyncTypes.swift", "GestureTestRun.swift"):
        assert not re.search(r"readSignal|RingSignalReading|connectHeldOnly|RingHeldLink", _swift(RINGSYNC / name)), name


def test_ring_nearbys_run_sends_nothing_and_uses_only_the_held_link():
    run = _swift(NEARBY_RUN)
    for word in ("write(", "discover(", ".connect(", "PacketGuard", "GuardContext", "GuardedWrite", "RingCommand"):
        assert word not in run, word
    assert "connectHeldOnly(" in run
    # It imports nothing that builds packets.
    assert re.findall(r"^import (\w+)", run, re.M) == ["Foundation"]


def test_only_ring_nearbys_run_connects_through_the_held_link():
    # Callers of connectHeldOnly( in the RingKit sources, the app and RingDiaryCore: the run (one call), the
    # phone's link and the fake (their own definitions), and the declaration in RingLink.swift.
    users = sorted(p.name for p in _all_swift(SOURCES, APP_ROOT, CORE_SOURCES)
                   if re.search(r"\bconnectHeldOnly\(", _swift(p)))
    assert users == ["CoreBluetoothLink.swift", "FakeRing.swift", "NearbyCheckRun.swift",
                     "PretendRingLink.swift", "RingLink.swift"]
    assert re.findall(r".*\bconnectHeldOnly\(.*", _swift(CB_LINK)) == [
        "    public func connectHeldOnly(timeout: Duration) async throws {"]
    assert re.findall(r".*\bconnectHeldOnly\(.*", _swift(RINGSYNC / "RingLink.swift")) == [
        "    func connectHeldOnly(timeout: Duration) async throws"]
    assert re.findall(r".*\bconnectHeldOnly\(.*", _swift(RINGSYNC / "FakeRing.swift")) == [
        "    public func connectHeldOnly(timeout: Duration) async throws {"]
    assert re.findall(r"\bconnectHeldOnly\(.*", _swift(NEARBY_RUN)) == ["connectHeldOnly(timeout: connectTimeout)"]


def test_ring_nearbys_numbers_are_the_same_in_both_packages():
    # RingSync cannot see RingDiaryCore, so NearbyCheckRun repeats NearbyPolicy's numbers and SignalTrend's
    # valid range. Each pair must be equal.
    run = _swift(NEARBY_RUN)
    rules = _swift(NEARBY_RULES)

    def one(pattern: str, text: str) -> str:
        found = re.findall(pattern, text)
        assert len(found) == 1, pattern
        return found[0]

    pairs = (("connectTimeout", "connectSeconds"), ("sessionLength", "sessionSeconds"),
             ("readInterval", "readIntervalSeconds"), ("quietAfterTimeout", "quietAfterTimeoutSeconds"),
             ("readTimeout", "readTimeoutSeconds"))
    for default, policy in pairs:
        seconds = one(rf"\b{default}: Duration = \.seconds\((\d+)\)", run)
        assert seconds == one(rf"\bstatic let {policy} = (\d+)\n", rules), default
    assert one(r"\bmaxMisses: Int = (\d+)", run) == one(r"\bstatic let maxMisses = (\d+)\n", rules)
    run_range = one(r"\bstatic let validRange: ClosedRange<Int> = (-?\d+) \.\.\. (-?\d+)\n", run)
    rules_range = one(r"\bstatic let validRange = (-?\d+) \.\.\. (-?\d+)\n", rules)
    assert run_range == rules_range == ("-110", "-1")


# ---------------------------------------------------------------- Ring nearby on the phone (the link and the app)

NEARBY_PAGE = APP_DIR / "RingNearbyPage.swift"
# connect's own lines that clear what the last connection left (its start block on the link's queue).
_CLEAR_LAST_CONNECTION = ("            self.characteristics.removeAll()\n"
                          "            self.events.removeAll()\n"
                          "            self.wantsPendingConnect = false\n"
                          "            self.connectedByItself = false\n")


def test_signal_strength_is_read_in_one_place_and_only_for_ring_nearby():
    roots = (RINGKIT, APP_ROOT, ROOT / "ios" / "RingDiaryCore")
    callers = [p for p in _all_swift(*roots) if "readRSSI(" in _swift(p)]
    assert callers == [CB_LINK]
    text = _swift(CB_LINK)
    assert text.count("readRSSI(") == 1 and "peripheral.readRSSI()" in text
    start, end = _function_body(text, "readSignal")
    assert "peripheral.readRSSI()" in text[start:end]
    # It parks its waiter in the signal slot, as a reading, and gives nil when no answer came in time.
    assert "func readSignal(timeout: Duration) async throws -> Int? {" in text
    assert "onTimeout: .success(nil)) { (shot: OneShot<Int?>) in" in text[start:end]
    assert "self.waits.park(shot, in: .signal)" in text[start:end]
    assert "shot.resume(.failure(RingLinkError.notConnected))" in text[start:end]
    assert text.count("didReadRSSI") == 1
    assert [p for p in _all_swift(*roots) if "didReadRSSI" in _swift(p)] == [CB_LINK]
    # The answer goes only to the read that is parked, taken as a reading; no answer is judged here.
    answer = _braced(text, text.index("didReadRSSI RSSI: NSNumber, error: Error?)"))
    assert "guard peripheral == self.peripheral else { return }" in answer
    assert "let reader: OneShot<Int?>? = waits.take(.signal)" in answer
    assert "reader?.resume(.success(error == nil ? RSSI.intValue : nil))" in answer
    assert "validRange" not in answer and "-110" not in answer
    # No duplicate-reporting scan: both scans keep coalescing on.
    assert "AllowDuplicatesKey: true" not in text
    assert text.count("CBCentralManagerScanOptionAllowDuplicatesKey: false") == 2
    # Only Ring nearby's run asks for a reading; the sync engine, the tests' runs and the app never do.
    users = sorted(p.name for p in _all_swift(SOURCES, APP_ROOT) if re.search(r"\breadSignal\(", _swift(p)))
    assert users == ["CoreBluetoothLink.swift", "FakeRing.swift", "NearbyCheckRun.swift",
                     "PretendRingLink.swift", "RingLink.swift"]
    link = _swift(RINGSYNC / "RingLink.swift")
    core = _braced(link, link.index("public protocol RingLink:"))
    assert "readSignal" not in core and "connectHeldOnly" not in core
    # PR 4 (the blink) adds FindBlinkRun.swift to this list; it does not exist on this branch.
    for name in ("SyncEngine.swift", "SyncTypes.swift", "GestureTestRun.swift"):
        assert not re.search(r"readSignal|RingSignalReading", _swift(RINGSYNC / name)), name
    # The run that reads the signal writes nothing, discovers nothing and connects only through the held link.
    run = _swift(NEARBY_RUN)
    for word in ("write(", "discover(", ".connect(", "PacketGuard", "GuardContext", "RingCommand"):
        assert word not in run, word
    assert "connectHeldOnly(" in run
    # The phone's link is the one that reads it.
    assert re.search(r"class CoreBluetoothLink: NSObject, RingSignalReading, @unchecked Sendable \{", text)
    # The wait slot it uses exists.
    waits = _swift(RINGSYNC / "LinkWaits.swift")
    assert "case power, connect, discover, write, ready, event, disconnect, signal\n" in waits


def test_R3_the_search_connects_only_to_a_ring_this_phone_knows():
    """Promise R3: in `didDiscover`, a search for the pinned ring goes on to connect exactly when
    `PinnedSearch.take` says so (its rules: PromiseSyncTests), with nothing else deciding before or after."""
    text = _swift(CB_LINK)
    found = text[text.index("didDiscover peripheral: CBPeripheral"):]
    search = found[found.index("if let pin = scanningForPin {"):found.index("startConnect(peripheral)")]
    lines = [ln.strip() for ln in search.splitlines() if ln.strip() and not ln.strip().startswith("//")]
    assert lines[1] == ("guard search?.take(address: address, peripheralID: peripheral.identifier) == true "
                        "else { return }")
    assert lines[2] == "central.stopScan()"
    assert search.count("return") == 1, "a second way out would keep the pinned ring from being reached"
    assert "adopt(peripheral)" in lines and "isRing(" not in search
    # Each connect starts clean, and the error comes from what this search saw.
    start, end = _function_body(text, "connect")
    body = text[start:end]
    assert body.index("search = nil") < body.index("reach(") < body.index("?.timeoutError(hold: hold)")
    start, end = _function_body(text, "reach")
    assert "self.search = PinnedSearch(pin: pin)" in text[start:end]
    assert text.count("search = nil") == 1 and text.count("PinnedSearch(pin:") == 1


def test_the_held_only_connect_never_scans():
    text = _swift(CB_LINK)
    start, end = _function_body(text, "connectHeldOnly")
    body = text[start:end]
    for word in ("scanForPeripherals", "retrievePeripherals(withIdentifiers:", "scanningForPin", ".scan("):
        assert word not in body, word
    # First it clears what the last connection left, exactly as connect's start block does, then it routes.
    assert body.count(_CLEAR_LAST_CONNECTION) == 1
    c_start, c_end = _function_body(text, "reach")   # connect's search
    assert _CLEAR_LAST_CONNECTION in text[c_start:c_end]
    assert body.index(_CLEAR_LAST_CONNECTION) < body.index("ConnectRoute.plan(")
    # Only the system's own link: connect only on .systemLink, with the held peripheral of that identifier,
    # through the same three lines as connect's held route (with a check for this app's own connection
    # between adopt and park); any other route fails at once.
    assert re.search(r"guard case \.systemLink\(let id\) = ConnectRoute\.plan\(pin: pin, hold: hold\),\s*"
                     r"let ring = held\.first\(where: \{ \$0\.identifier == id \}\) else \{\s*"
                     r"shot\.resume\(\.failure\(RingLinkError\.notHeldBySystem\)\)\s*return\s*\}", body)
    held_route = ("                self.adopt(ring)\n"
                  "                self.waits.park(shot, in: .connect)\n"
                  "                self.startConnect(ring)\n")
    assert held_route in text[c_start:c_end]
    # Between adopt and the connect, a connection this app has already (connect's first two branches) is
    # used as it is: success, and nothing is connected.
    connected_already = re.findall(r"self\.adopt\(ring\)\s*if ring\.state == \.connected \{\s*"
                                   r"self\.reachedPinnedRing = true\s*shot\.resume\(\.success\(\(\)\)\)\s*return\s*\}\s*"
                                   r"self\.waits\.park\(shot, in: \.connect\)\s*self\.startConnect\(ring\)\s*\}", body)
    assert len(connected_already) == 1
    assert body.count("self.adopt(") == 1 and body.count("shot.resume(.success(()))") == 1
    assert "current.state == .connected" in text[c_start:c_end] and "restored.state == .connected" in text[c_start:c_end]
    assert body.count("startConnect(") == 1 and "connect(" not in body.replace("startConnect(", "")
    assert "throw RingLinkError.notHeldBySystem" in body   # no ring chosen: nothing is tried either
    # The same wait for Bluetooth as connect, and a timeout of its own.
    assert "try await waitForPoweredOn(timeout: min(timeout, .seconds(5)))" in body
    assert "onTimeout: .failure(RingLinkError.connectTimedOut)" in body
    # The cleanup drops only a connection still being made: at once, or as soon as Bluetooth is on (the
    # system ignores a cancel sent before), through the same helper as connect's cleanup.
    cleanup = body[body.index("} cleanup: {"):]
    assert "peripheral.state != .connected" in cleanup and "self.cancelOrDefer(peripheral)" in cleanup
    h_start, h_end = _function_body(text, "cancelOrDefer")
    assert "central.cancelPeripheralConnection(peripheral)" in text[h_start:h_end]
    # Callers: the run, and the definitions (the phone's link, the fake) and the declaration. PR 4 adds the
    # blink's run (FindBlinkRun.swift), which does not exist on this branch.
    users = sorted(p.name for p in _all_swift(SOURCES, APP_ROOT, CORE_SOURCES)
                   if re.search(r"\bconnectHeldOnly\(", _swift(p)))
    assert users == ["CoreBluetoothLink.swift", "FakeRing.swift", "NearbyCheckRun.swift",
                     "PretendRingLink.swift", "RingLink.swift"]


def test_a_drop_ends_a_signal_read_with_not_connected():
    text = _swift(CB_LINK)
    dropped = _braced(text, text.index("didDisconnectPeripheral peripheral: CBPeripheral"))
    take = "let reader: OneShot<Int?>? = waits.take(.signal)\n        reader?.resume(.failure(RingLinkError.notConnected))"
    assert dropped.count(take) == 1
    at = dropped.index(take)
    # After the let-go's own waiter is resumed, before the drop is handed on.
    waiting = dropped.index("if waits.isWaiting(.disconnect) {")
    assert waiting < at < dropped.index("deliver(.disconnected(")
    # Not through the Void helper or the connectFailed loop: those take a OneShot<Void>, which would empty the
    # slot without resuming the read.
    loop = re.search(r"for slot in \[([^\]]*)\]", dropped).group(1)
    assert loop == "LinkWaitSlot.connect, .discover, .write, .ready"
    assert not re.search(r"\bresume\(\s*\.signal", text)
    assert "LinkWaitSlot.signal" not in text


# The ring users in the app's model: each returns before its first link use while a page holds the link.
_EXCLUSIVE_GUARDS = {
    "findRing": r"guard !isDemo, !isFinding, syncTask == nil, !exclusiveLinkUse else \{ return \}",
    "ringCameIntoRange": r"guard !exclusiveLinkUse else \{ return \}",
    "runSync": r"guard syncTask == nil, !isFinding, !exclusiveLinkUse else \{ return false \}",
    "armIfDue": r"guard let link, store != nil, pinStore\.load\(\) != nil, syncTask == nil, !isFinding, "
                r"!exclusiveLinkUse else \{ return \}",
}


def _line_of(code: str, at: int) -> int:
    return code.count("\n", 0, at) + 1


def _if_depths(code: str) -> dict[int, int]:
    """The #if nesting depth of each line (1-based): an #if adds one, #endif takes one off, and #elseif and
    #else keep the depth. A directive line has the depth of the block it opens, switches or closes."""
    depths: dict[int, int] = {}
    depth = 0
    for number, line in enumerate(code.splitlines(), 1):
        directive = _DIRECTIVE.match(line)
        if directive and directive.group(1) == "if":
            depth += 1
        depths[number] = depth
        if directive and directive.group(1) == "endif":
            depth -= 1
            assert depth >= 0, f"#endif without #if at line {number}"
    assert depth == 0, "an #if is not closed"
    return depths


def _outside_every_if(code: str, at: int) -> bool:
    """Whether the code at offset `at` lies outside every #if, whatever its condition."""
    return _if_depths(code)[_line_of(code, at)] == 0


def _check_exclusive_link_use_guards(code: str):
    for name, pattern in _EXCLUSIVE_GUARDS.items():
        start, end = _function_body(code, name)
        body = code[start:end]
        guard = re.search(pattern, body)
        assert guard, name
        first_use = _LINK_OR_SYNC.search(body)
        assert first_use and guard.end() <= first_use.start(), name
        # Outside every #if, not only the test flags: a Release build has the check too.
        for match in re.finditer(r"!exclusiveLinkUse\b", body):
            assert _outside_every_if(code, start + match.start()), name
    for name in ("syncAsOnOpening", "syncNow"):
        start, end = _function_body(code, name)
        checks = list(re.finditer(r"!exclusiveLinkUse\b", code[start:end]))
        assert checks, name
        for match in checks:
            assert _outside_every_if(code, start + match.start()), name


def test_every_ring_user_in_the_app_checks_exclusive_link_use():
    code = _swift(SYNC_MODEL)
    flagged = {number for number, _, gated in _flag_blocks(code, "RING_GESTURE_TEST") if gated}
    _check_exclusive_link_use_guards(code)
    # In ringCameIntoRange it is the first line, before the let-go that would drop a page's connection.
    start, end = _function_body(code, "ringCameIntoRange")
    body = code[start:end]
    assert re.match(r"\{\s*guard !exclusiveLinkUse else \{ return \}", body)
    assert body.index("!exclusiveLinkUse") < body.index("cancelConnectionNow")
    # Opening the app: its decision (also run when a page lets go in front) never syncs while a page holds it.
    start, end = _function_body(code, "appBecameActive")
    assert "syncAsOnOpening()" in code[start:end] and "runSync(" not in code[start:end]
    start, end = _function_body(code, "syncAsOnOpening")
    assert re.search(r"let open: OpenSync = pinStore\.load\(\) != nil && syncTask == nil && !isFinding "
                     r"&& !exclusiveLinkUse\n", code[start:end])
    # Sync now waits while a page holds the link: it asks, and the sync runs once the page has let go.
    start, end = _function_body(code, "syncNow")
    body = code[start:end]
    asked = re.search(r"guard !exclusiveLinkUse else \{\s*syncNowAsked = true\s*return\s*\}", body)
    assert asked and asked.end() < body.index("runSync(")
    assert re.search(r"var isSyncing: Bool \{ syncFraction != nil \|\| syncNowAsked \}", code)
    # Only startNearby takes the link, and only endExclusiveUse gives it back (runBlinkTest is PR 5).
    takes = [m.start() for m in re.finditer(r"\bexclusiveLinkUse\s*=\s*true\b", code)]
    start, end = _function_body(code, "startNearby")
    assert len(takes) == 1 and start < takes[0] < end
    gives = [m.start() for m in re.finditer(r"(?<!var )\bexclusiveLinkUse\s*=\s*false\b", code)]
    start, end = _function_body(code, "endExclusiveUse")
    assert len(gives) == 1 and start < gives[0] < end
    assert re.search(r"\{\s*guard exclusiveLinkUse else \{ return \}\s*exclusiveLinkUse = false\n", code[start:end])
    # Then the first that applies: a Sync now asked meanwhile (the person's tap, so userActive), opening the
    # app's decision, or the plan.
    rest = code[start:end]
    assert rest.index("if syncNowAsked {") < rest.index("syncNowAsked = false") \
        < rest.index("runSync(userActive: true, trigger: .manual)") \
        < rest.index("UIApplication.shared.applicationState == .active") < rest.index("syncAsOnOpening(trigger: .automatic)") \
        < rest.index("planAutomaticSync()", rest.index("syncAsOnOpening("))
    assert "@Published private(set) var exclusiveLinkUse = false" in code
    assert _line_of(code, code.index("var exclusiveLinkUse = false")) not in flagged
    # startNearby's first guard starts with the shared rule, as a condition of its own; the gesture test's lock
    # knows about the page.
    first_guard = re.search(r"\bguard\b[^\n]*", code[_function_body(code, "startNearby")[0]:])
    assert first_guard and re.match(r"guard NearbyPolicy\.mayStart\(syncRunning: syncTask != nil, choosingRing: "
                                    r"isFinding, linkHeld: exclusiveLinkUse,", first_guard.group(0))
    assert re.search(r"RingLinkLock\(syncRunning: syncTask != nil, findingRing: isFinding, gestureTestRunning: "
                     r"gestureTest != nil,\s*exclusiveLinkUse: exclusiveLinkUse\)", code)
    # No other app file sets it, or calls what only the model may call.
    for path in _all_swift(APP_ROOT):
        if path != SYNC_MODEL:
            assert not re.search(r"\bexclusiveLinkUse\s*=|\bendExclusiveUse\(|\bsyncNowAsked\b", _swift(path)), path.name
    # Choose my ring's button is disabled while a page holds the link: findRing would return without a word.
    settings = _swift(APP_DIR / "RingSettingsSection.swift")
    chooser = settings[settings.index("ring.findRing()"):settings.index(".asksBeforeAnotherRing()", settings.index("ring.findRing()"))]
    assert ".disabled(ring.isFinding || ring.isSyncing || ring.exclusiveLinkUse)" in chooser


def test_ring_nearby_starts_in_one_place():
    code = _swift(SYNC_MODEL)
    start, end = _function_body(code, "startNearby")
    session = code[start:end]
    # The run is made only here, over the model's one link, and only after the checks.
    for path in _all_swift(APP_ROOT):
        uses = len(re.findall(r"\bNearbyCheckRun\(", _swift(path)))
        assert uses == (1 if path == SYNC_MODEL else 0), path.name
    assert session.count("NearbyCheckRun(link: link)") == 1
    assert session.index("let link = makeLink()") < session.index("NearbyCheckRun(link: link)")
    assert session.index("guard NearbyPolicy.mayStart(") < session.index("exclusiveLinkUse = true") \
        < session.index("NearbyCheckRun(")
    for check in ("!isDemo", "pinStore.load() != nil", "nearbyRange() == .inRange", "nearbySessionsLeft() > 0"):
        assert check in session[:session.index("exclusiveLinkUse = true")], check
    # Step 2 of the design, as the gesture test does it: count, the arm timer and the pending connect, the
    # background time named "Ring nearby" whose expiry stops the session, the screen kept awake.
    step2 = session[session.index("exclusiveLinkUse = true"):session.index("NearbyCheckRun(")]
    for line in ("countNearbySession()", "armTimer?.cancel()", "link.cancelPendingConnect()",
                 'beginBackgroundTask(withName: "Ring nearby")',
                 "MainActor.assumeIsolated { RingSyncModel.shared.nearbyBackgroundTimeRanOut() }",
                 "UIApplication.shared.isIdleTimerDisabled = true"):
        assert line in step2, line
    # The screen is kept awake only here, and let sleep again at the session's end and when the background
    # time runs out.
    assert len(re.findall(r"isIdleTimerDisabled = true", code)) == 1
    offs = [m.start() for m in re.finditer(r"isIdleTimerDisabled = false", code)]
    expiry = _function_body(code, "nearbyBackgroundTimeRanOut")
    assert len(offs) == 2
    assert any(start < at < end for at in offs) and any(expiry[0] < at < expiry[1] for at in offs)
    for path in _all_swift(APP_ROOT):
        if path != SYNC_MODEL:
            assert "isIdleTimerDisabled" not in _swift(path), path.name
    # Always at the end: the screen, the background time, the link given back, after the run returned.
    end_path = session[session.index("let result = await task.value"):]
    assert end_path.index("UIApplication.shared.isIdleTimerDisabled = false") < end_path.index("endExclusiveUse()")
    assert "endNearbyBackgroundTask()" in end_path
    # The link is given back in one place only: the session's own end, once, after the run (and so its
    # disconnect()) has returned. The background-time handler stops the run, drops the connection, lets the
    # screen sleep and ends the background task, but leaves the switch alone: the run has not let go yet.
    calls = [m.start() for m in re.finditer(r"(?<!func )\bendExclusiveUse\(\)", code)]
    s_start, s_end = _function_body(code, "startNearby")
    assert len(calls) == 1 and s_start + session.index("let result = await task.value") < calls[0] < s_end
    assert session.count("endExclusiveUse()") == 1
    body = code[expiry[0]:expiry[1]]
    for line in ("nearbyRun?.cancel()", "nearbyTask?.cancel()", "link?.cancelConnectionNow()",
                 "UIApplication.shared.isIdleTimerDisabled = false", "endNearbyBackgroundTask()"):
        assert line in body, line
    for word in ("exclusiveLinkUse", "endExclusiveUse", "runSync", "planAutomaticSync", "syncAsOnOpening",
                 "syncNowAsked"):
        assert word not in body, word
    assert body.index("isIdleTimerDisabled = false") < body.index("endNearbyBackgroundTask()")
    # The readings reach the main actor in order, through one stream, and one loop feeds the meter: never a
    # task per reading. The session waits for that loop, so the last reading shows before the end line.
    assert session.count("AsyncStream") == 1 and session.count("for await") == 1
    reading = _braced(session, session.index("NearbyCheckRun(link: link)"))
    assert "feed.yield(NearbyReading(sequence: numbers.next(), dBm: dBm, at: at))" in reading
    assert "Task" not in reading
    assert "self.nearbyMeter.take(reading)" in session
    assert end_path.index("feed.finish()") < end_path.index("await shown.value") < end_path.index("lastNearbyEnd = end")
    # A tap that starts nothing returns nil and changes nothing the page shows: the last session's end line
    # and Look again stay, and the page works out why from the current state (its refusal line).
    refused = re.search(r"UIApplication\.shared\.applicationState == \.active else \{([^}]*)\}", session)
    assert refused and refused.group(1).strip() == "return nil"
    assert "lastNearbyEnd = nil" in session[session.index("exclusiveLinkUse = true"):]
    assert len(re.findall(r"\blastNearbyEnd = ", code)) == 3   # cleared at a start, set at the end, forgotten
    start, end = _function_body(code, "forgetLastNearbyEnd")
    assert re.fullmatch(r"\{\s*guard nearbyRun == nil else \{ return \}\s*lastNearbyEnd = nil\s*\}", code[start:end])
    assert "@Published private(set) var lastNearbyEnd: NearbyEnd? = nil" in code
    for path in _all_swift(APP_ROOT):
        assert not re.search(r"\bNearbyOutcome\b|\bnearbyOutcome\b", _swift(path)), path.name
    for path in (SYNC_MODEL, NEARBY_PAGE):
        assert ".refused" not in _swift(path), path.name
    # Stop cancels the run and its task, nothing more; the session's own end lets the ring go.
    start, end = _function_body(code, "cancelNearby")
    assert re.fullmatch(r"\{\s*nearbyRun\?\.cancel\(\)\s*nearbyTask\?\.cancel\(\)\s*\}", code[start:end])
    # The page feeds nothing itself: no rule of the meter, no link, no Bluetooth, no guard.
    page = _swift(NEARBY_PAGE)
    for word in ("SignalTrend", "AnnouncementGate", "readSignal", "connectHeldOnly", "NearbyCheckRun(", "PacketGuard",
                 "CoreBluetooth", "import RingSync", "makeLink", "isIdleTimerDisabled"):
        assert word not in page, word
    for call in ("ring.startNearby()", "ring.cancelNearby()", "ring.nearbyRange()", "ring.nearbyRefusal(range: range)"):
        assert call in page, call
    # Right after every tap, whatever it gave, the page asks the "connected now" line again, so the button and
    # the lines follow the state at once; the result line shows only a session's end, and only while it is
    # still true: an ending that only says how things stand shows none, and "can't read the signal" (which
    # says the phone is connected) shows only while the range is inRange.
    assert page.count("ring.startNearby()") == 1
    assert re.search(r"_ = await ring\.startNearby\(\)\s*range = ring\.nearbyRange\(\)", page)
    assert "@Binding var range: NearbyRange" in page and "NearbySessionRows(range: $range," in page
    start = page.index("private var resultLine: String? {")
    result_line = page[start:page.index("\n    }\n", start)]
    assert "guard let end = ring.lastNearbyEnd else { return nil }" in result_line
    assert "case .notHeld, .bluetoothOff, .bluetoothNotAllowed: return nil" in result_line
    assert "case .signalUnreadable where range != .inRange: return nil" in result_line
    assert "default: return NearbyWording.line(for: end)" in result_line
    assert "private var lookedBefore: Bool { ring.lastNearbyEnd != nil }" in page
    assert re.search(r"\.onAppear \{\s*ring\.forgetLastNearbyEnd\(\)\s*\}", page)
    # Leaving the page or the app no longer being active stops a session, as on the gesture test page.
    assert re.search(r"\.onDisappear \{\s*ring\.cancelNearby\(\)\s*\}", page)
    assert re.search(r"\.onChange\(of: scenePhase\) \{ _, phase in\s*if phase != \.active \{ ring\.cancelNearby\(\) \}",
                     page)
    # The Bluetooth-off error the link gives (waitForPoweredOn, for a powered-off state) is the one the model
    # turns into "Bluetooth is off".
    link = _swift(CB_LINK)
    assert 'case .poweredOff: return .bluetoothUnavailable("Bluetooth is off")' in link
    assert 'case .notReached(.bluetoothUnavailable("Bluetooth is off")): return .bluetoothOff' in code


def _bluetooth_off_literals(link: str, model: str) -> tuple[list[str], list[str]]:
    """The text CoreBluetoothLink gives for a powered-off state, and the text the model's nearbyEnd(for:)
    matches to say "Bluetooth is off"."""
    given = re.findall(r'case \.poweredOff: return \.bluetoothUnavailable\(("(?:[^"\\]|\\.)*")\)', link)
    start, end = _function_body(model, "nearbyEnd")
    matched = re.findall(r'case \.notReached\(\.bluetoothUnavailable\(("(?:[^"\\]|\\.)*")\)\): return \.bluetoothOff',
                         model[start:end])
    return given, matched


def test_ring_nearby_knows_bluetooth_is_off_by_the_links_own_words():
    # The model recognises a powered-off Bluetooth by the error's text: that text must be the very one the
    # link returns for .poweredOff, or a session ended by Bluetooth being off would say "couldn't reach".
    given, matched = _bluetooth_off_literals(_swift(CB_LINK), _swift(SYNC_MODEL))
    assert len(given) == 1 and len(matched) == 1
    assert matched[0] == given[0]


def test_ring_nearbys_session_count_uses_one_key():
    code = _swift(SYNC_MODEL)
    assert re.findall(r'"nearby\.[\w.]*"', code) == ['"nearby.sessions"']
    for path in _all_swift(APP_ROOT):
        if path != SYNC_MODEL:
            assert "nearby.sessions" not in path.read_text(), path.name
    start, end = _function_body(code, "nearbySessionsLeft")
    assert "NearbyPolicy.sessionsLeft(stored: storedNearbySessions(), today: Self.nearbyToday())" in code[start:end]
    start, end = _function_body(code, "nearbyToday")
    assert "String(WallClock.isoMinute(Date()).prefix(10))" in code[start:end]

