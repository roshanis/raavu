// RingStoreTests: the recovery code of Your backups (issue 298). The three codes with their keys were worked out a second
// time in Python from the description in BackupRecoveryCode.swift. All made up.
import Foundation
import XCTest
@testable import RingStore

final class BackupRecoveryCodeTests: XCTestCase {
    /// The code, its key and the key's id for the bytes 0 to 15, for zeros and for 255s.
    private let known = [
        ("000G-40R4-0M30-E209-185G-R38E-1YHZ", "000102030405060708090a0b0c0d0e0fb67c7051ce56dede6c2ce11dcb8d40e6", "30af65975a1a3db8"),
        ("0000-0000-0000-0000-0000-0000-011V", "00000000000000000000000000000000d4705346afcc951a5933814215b76a5e", "720507454b419d6f"),
        ("ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZKY", "ffffffffffffffffffffffffffffffff8a6629be724900793c289304d64570fc", "6eff61fefa9edfe3"),
    ]

    private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    /// A change here would shut out everybody who has written down a code.
    func testACodeAlwaysStandsForTheSameKey() throws {
        for (text, key, id) in known {
            let code = try BackupRecoveryCode(typed: text)
            XCTAssertEqual(hex(code.key), key)
            XCTAssertEqual(hex(BackupLock.keyID(code.key)), id)
            XCTAssertEqual(code.text, text)
            XCTAssertEqual(BackupRecoveryCode(key: code.key), code)
        }
    }

    func testNewCodesDifferAndComeBackFromTheirKeyAndTheirText() throws {
        var seen = Set<String>()
        for _ in 0..<200 {
            let code = BackupRecoveryCode.new()
            XCTAssertTrue(seen.insert(code.text).inserted)
            XCTAssertEqual(code.key.count, 32)
            XCTAssertEqual(code.groups.map(\.count), Array(repeating: 4, count: 7))
            XCTAssertEqual(BackupRecoveryCode(key: code.key), code)
            XCTAssertEqual(try BackupRecoveryCode(typed: code.text), code)
        }
    }

    /// The keys of 0.7.5 and before are 32 random bytes: no code can stand for one.
    func testAKeyFromBeforeTheCodeHasNone() {
        XCTAssertNil(BackupRecoveryCode(key: Data((0..<32).map { UInt8($0) })))
        XCTAssertNil(BackupRecoveryCode(key: Data()))
        var key = BackupRecoveryCode.new().key
        key[31] ^= 1
        XCTAssertNil(BackupRecoveryCode(key: key))
        XCTAssertNil(BackupRecoveryCode(key: key + Data([0])))
    }

    func testHowItIsTypedDoesNotMatter() throws {
        let code = try BackupRecoveryCode(typed: known[0].0)
        for typed in ["000g40r40m30e209185gr38e1yhz", " 000G 40R4\n0M30 E209 185G R38E 1YHZ ", "OOOG–40R4—0M3O-E2O9-I85G-R38E-lYHZ"] {
            XCTAssertEqual(try BackupRecoveryCode(typed: typed), code, typed)
        }
    }

    func testWhatIsWrongWithWhatWasTyped() {
        func problem(_ typed: String) -> BackupRecoveryCode.TypingProblem? {
            do {
                _ = try BackupRecoveryCode(typed: typed)
                return nil
            } catch { return error as? BackupRecoveryCode.TypingProblem }
        }
        XCTAssertEqual(problem(""), .length(0))
        XCTAssertEqual(problem("000G-40R4"), .length(8))
        XCTAssertEqual(problem(known[0].0 + "0"), .length(29))
        XCTAssertEqual(problem("U" + known[0].0.dropFirst()), .unknownSign("U"))
        XCTAssertEqual(problem("000G-40R4-0M30-E209-185G-R38E-1YHY"), .mistyped)
        // Two signs that changed places.
        XCTAssertEqual(problem("00G0-40R4-0M30-E209-185G-R38E-1YHZ"), .mistyped)
    }

    /// Only for the copies it is typed for: nothing else can tell which sign was meant.
    func testOneWrongSignIsPutRightForTheCopiesAtHand() throws {
        let code = try BackupRecoveryCode(typed: known[0].0), id = BackupLock.keyID(code.key)
        let plain = Array(code.groups.joined())
        for at in plain.indices {
            var typed = plain
            typed[at] = plain[at] == "8" ? "B" : "8"
            XCTAssertEqual(try BackupRecoveryCode(typed: String(typed), for: [Data(repeating: 9, count: 8), id]), code, "sign \(at)")
        }
        var two = plain
        (two[0], two[9]) = ("5", "S")
        for (typed, ids) in [(two, [id]), (["8"] + plain.dropFirst(), [Data(repeating: 9, count: 8)]), (["8"] + plain.dropFirst(), [])] {
            XCTAssertThrowsError(try BackupRecoveryCode(typed: String(typed), for: Set(ids))) {
                XCTAssertEqual($0 as? BackupRecoveryCode.TypingProblem, .mistyped)
            }
        }
    }

    /// A right code is never "put right" into another one.
    func testARightCodeForOtherCopiesStaysWhatItIs() throws {
        let other = BackupRecoveryCode.new()
        XCTAssertEqual(try BackupRecoveryCode(typed: other.text, for: [BackupLock.keyID(BackupRecoveryCode.new().key)]), other)
    }

    func testTheCheckThatItWasSaved() throws {
        let code = try BackupRecoveryCode(typed: known[0].0)
        XCTAssertTrue(code.matches("e2o9", group: 3))
        XCTAssertTrue(code.matches(" E 209 ", group: 3))
        XCTAssertTrue(code.matches(known[0].0, group: 3))
        for wrong in ["", "E20", "E208", "185G", "E209E209", "E2U9"] { XCTAssertFalse(code.matches(wrong, group: 3), wrong) }
    }

    /// The problem that is shown or logged never holds what was typed: that can be most of the code.
    func testAProblemSaysNothingOfTheCode() {
        XCTAssertThrowsError(try BackupRecoveryCode(typed: "000G-40R4-0M30-E209-185G-R38E-1YHY")) {
            XCTAssertFalse(String(describing: $0).contains("40R4"))
        }
    }

    // MARK: - Which key locks a copy

    func test_D9_aCopyIsLockedWithTheKeyOfTheSavedCode() {
        let mine = BackupRecoveryCode.new().key, newer = BackupRecoveryCode.new().key
        // Another phone on the same Apple account made a newer key.
        for last in [[], [BackupLock.keyID(newer)]] {
            XCTAssertEqual(BackupKeyChoice.forNewCopy(held: [newer, mine], codeKeyID: BackupLock.keyID(mine), inUse: last), .use(mine))
        }
    }

    /// Without a saved code the key stays the one in use, in whichever order the keychain gives them: after a restore that is the
    /// key that opened the copy, and its code can be written down somewhere.
    func test_D9_withoutASavedCodeTheKeyInUseStays() {
        let mine = BackupRecoveryCode.new().key, other = BackupRecoveryCode.new().key
        for held in [[other, mine], [mine, other]] {
            XCTAssertEqual(BackupKeyChoice.forNewCopy(held: held, codeKeyID: nil, inUse: [BackupLock.keyID(mine)]), .use(mine))
            XCTAssertEqual(BackupKeyChoice.forNewCopy(held: held, codeKeyID: nil, inUse: []), .use(held[0]))
        }
        // It is gone for a while: the other one stays the same meanwhile, and it is used again once it is back.
        let third = BackupRecoveryCode.new().key, inUse = [mine, other].map(BackupLock.keyID)
        XCTAssertEqual(BackupKeyChoice.forNewCopy(held: [third, other], codeKeyID: nil, inUse: inUse), .use(other))
        XCTAssertEqual(BackupKeyChoice.forNewCopy(held: [third, other, mine], codeKeyID: nil, inUse: inUse), .use(mine))
        // It is gone, and no code is saved that would need it.
        XCTAssertEqual(BackupKeyChoice.forNewCopy(held: [other], codeKeyID: nil, inUse: [BackupLock.keyID(mine)]), .use(other))
        XCTAssertEqual(BackupKeyChoice.forNewCopy(held: [], codeKeyID: nil, inUse: [BackupLock.keyID(mine)]), .makeNew)
    }

    /// Never another key without a word: the person counts on their code.
    func test_D9_withoutTheKeyOfTheSavedCodeNothingIsLocked() {
        let gone = BackupLock.keyID(BackupRecoveryCode.new().key)
        XCTAssertEqual(BackupKeyChoice.forNewCopy(held: [BackupRecoveryCode.new().key], codeKeyID: gone, inUse: []), .codeKeyMissing)
        XCTAssertEqual(BackupKeyChoice.forNewCopy(held: [], codeKeyID: gone, inUse: [gone]), .codeKeyMissing)
    }
}
