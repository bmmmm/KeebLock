import Testing
@testable import KeebLock

struct KeyClassifierTests {

    // MARK: - classify: function keys

    @Test func everyFunctionKeycodeClassifiesAsFunction() {
        // F-keys produce no printable chars via the tap; pass an empty string
        // so the letter/number fallbacks can't accidentally catch them.
        for keycode in KeyClassifier.functionKeycodes {
            #expect(KeyClassifier.classify(keycode: keycode, chars: "") == .function)
        }
    }

    // A function keycode wins even when the layout produces a letter-like
    // char for it — keycode checks come before the char checks.
    @Test func functionKeycodeTakesPrecedenceOverChars() {
        #expect(KeyClassifier.classify(keycode: 122, chars: "a") == .function)
    }

    // MARK: - classify: control keys

    @Test func everyControlKeycodeClassifiesAsControl() {
        for keycode in KeyClassifier.controlKeycodes {
            #expect(KeyClassifier.classify(keycode: keycode, chars: "") == .control)
        }
    }

    // Arrow keys (123–126) can emit private-use codepoints that pass isLetter
    // on some layouts; the control-keycode check must still win.
    @Test func arrowKeyWithLetterLikeCharStaysControl() {
        for keycode in [UInt16(123), 124, 125, 126] {
            #expect(KeyClassifier.classify(keycode: keycode, chars: "\u{F702}") == .control)
        }
    }

    // Space (49) produces a printable " " that is neither letter nor number;
    // without the control-keycode check it would fall through to .symbol.
    @Test func spaceClassifiesAsControlNotSymbol() {
        #expect(KeyClassifier.classify(keycode: 49, chars: " ") == .control)
    }

    // MARK: - classify: letters / numbers / symbols

    @Test func letterClassifiesAsLetter() {
        // 9 = "v" on US ANSI, not in the function/control tables.
        #expect(KeyClassifier.classify(keycode: 9, chars: "v") == .letter)
    }

    @Test func numberClassifiesAsNumber() {
        // 29 = "0" on US ANSI.
        #expect(KeyClassifier.classify(keycode: 29, chars: "0") == .number)
    }

    @Test func punctuationClassifiesAsSymbol() {
        // 43 = "," on US ANSI (not in any table); a comma is neither letter
        // nor number.
        for symbol in [",", ".", ";", "'", "-", "=", "[", "]", "/", "\\"] {
            #expect(KeyClassifier.classify(keycode: 43, chars: symbol) == .symbol)
        }
    }

    // No produced characters and no keycode-table hit → symbol (the final
    // else). e.g. a dead-key or an exotic keycode with empty chars.
    @Test func emptyCharsWithUnknownKeycodeClassifiesAsSymbol() {
        #expect(KeyClassifier.classify(keycode: 200, chars: "") == .symbol)
    }

    // A non-ASCII letter (Greek/Cyrillic) still counts as a letter — classify
    // uses Character.isLetter, which is Unicode-aware.
    @Test func nonASCIILetterClassifiesAsLetter() {
        #expect(KeyClassifier.classify(keycode: 9, chars: "β") == .letter)
        #expect(KeyClassifier.classify(keycode: 9, chars: "я") == .letter)
    }

    // MARK: - classify: never returns .media

    @Test func classifyNeverReturnsMedia() {
        // Sweep the whole real-hardware keycode range plus a few chars.
        for keycode in UInt16(0)...127 {
            for chars in ["", "a", "1", ",", " "] {
                #expect(KeyClassifier.classify(keycode: keycode, chars: chars) != .media)
            }
        }
    }

    // MARK: - matchCharacter (codeword input)

    @Test func asciiAlphanumericFromTheLayoutWins() {
        // AZERTY: keycode 12 produces "a" where US-ANSI has "q".
        #expect(KeyClassifier.matchCharacter(chars: "a", keycode: 12) == "a")
        #expect(KeyClassifier.matchCharacter(chars: "7", keycode: 26) == "7")
        // AZERTY digits need Shift; the numpad (89) isn't in the map at all.
        #expect(KeyClassifier.matchCharacter(chars: "7", keycode: 89) == "7")
        // No map entry needed when the layout already yields ASCII.
        #expect(KeyClassifier.matchCharacter(chars: "z", keycode: 200) == "z")
    }

    // Every row of usLayoutMap is a vector here: the keycode decides the
    // result, not the incoming glyph.
    @Test func nonASCIIFallsBackToUSLayoutForEveryMappedKeycode() {
        for (keycode, expected) in KeyClassifier.usLayoutMap {
            #expect(KeyClassifier.matchCharacter(chars: "β", keycode: keycode) == expected)
        }
    }

    // Letter keys that produce punctuation, a combining mark or nothing on
    // non-Latin layouts must fall back too, or codewords containing that
    // letter can never be typed.
    @Test func letterKeyWithoutLetterOutputFallsBackToUSLayout() {
        #expect(KeyClassifier.matchCharacter(chars: ";", keycode: 12) == "q")        // Greek
        #expect(KeyClassifier.matchCharacter(chars: "/", keycode: 12) == "q")        // Hebrew
        #expect(KeyClassifier.matchCharacter(chars: "\u{0E31}", keycode: 0) == "a") // combining mark
        #expect(KeyClassifier.matchCharacter(chars: "", keycode: 0) == "a")          // dead key
    }

    // One key, two letters: feeding both would turn "b" into "bb".
    @Test func multiCharacterKeyYieldsOneCharacter() {
        #expect(KeyClassifier.matchCharacter(chars: "\u{0644}\u{0627}", keycode: 11) == "b") // Arabic lam-alef
    }

    @Test func keyOutsideTheUSMapWithoutASCIIOutputIsIgnored() {
        #expect(KeyClassifier.matchCharacter(chars: "β", keycode: 10) == nil)
        #expect(KeyClassifier.matchCharacter(chars: ",", keycode: 43) == nil)
        #expect(KeyClassifier.matchCharacter(chars: " ", keycode: 49) == nil)
    }

    // MARK: - nxToFnKeycode (media keys)

    @Test func mediaKeysProjectOntoExpectedFKeys() {
        let expected: [Int: UInt16] = [
            0: 111, 1: 103, 2: 120, 3: 122, 7: 109,
            16: 100, 17: 101, 18: 98, 19: 101, 20: 98,
        ]
        #expect(KeyClassifier.nxToFnKeycode == expected)
    }

    // FAST/REWIND (19/20) must land on the same F-keys as NEXT/PREVIOUS
    // (17/18) so the wipe is hardware-generation agnostic.
    @Test func fastRewindShareFKeysWithNextPrevious() {
        #expect(KeyClassifier.nxToFnKeycode[19] == KeyClassifier.nxToFnKeycode[17])
        #expect(KeyClassifier.nxToFnKeycode[20] == KeyClassifier.nxToFnKeycode[18])
    }

    // Every projected F-key keycode is a real function keycode, so the wipe
    // lands on an actual on-screen F-key position.
    @Test func everyMediaProjectionIsAFunctionKeycode() {
        for fKeycode in KeyClassifier.nxToFnKeycode.values {
            #expect(KeyClassifier.functionKeycodes.contains(fKeycode))
        }
    }

    // An NX_KEYTYPE with no projection has no entry — the event tap routes
    // those through the unmapped sentinel instead.
    @Test func unmappedNXKeyTypeHasNoProjection() {
        // 10 = Mission Control-ish codes / others not in the map.
        #expect(KeyClassifier.nxToFnKeycode[10] == nil)
        #expect(KeyClassifier.nxToFnKeycode[999] == nil)
    }

    // MARK: - unmappedMediaKeycode sentinel

    @Test func sentinelIsUInt16Max() {
        #expect(KeyClassifier.unmappedMediaKeycode == UInt16.max)
    }

    // The sentinel must not collide with any real key: it's above every
    // function/control keycode and above the 179 KeyboardPositionMap ceiling.
    @Test func sentinelDoesNotCollideWithRealKeycodes() {
        #expect(!KeyClassifier.functionKeycodes.contains(KeyClassifier.unmappedMediaKeycode))
        #expect(!KeyClassifier.controlKeycodes.contains(KeyClassifier.unmappedMediaKeycode))
        #expect(KeyClassifier.unmappedMediaKeycode > 179)
        #expect(!KeyClassifier.nxToFnKeycode.values.contains(KeyClassifier.unmappedMediaKeycode))
    }

    // MARK: - table integrity

    // Function and control tables are disjoint — no keycode may bucket two
    // ways, or classify's ordering would silently mask a table bug.
    @Test func functionAndControlTablesAreDisjoint() {
        #expect(KeyClassifier.functionKeycodes.isDisjoint(with: KeyClassifier.controlKeycodes))
    }
}
