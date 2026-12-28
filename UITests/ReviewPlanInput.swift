import AppKit
import XCTest

extension XCUIApplication {
    /// A Chinese input source can leave Latin test literals in marked text.
    /// Ask that input source to commit the raw spelling before entering a
    /// space, punctuation, or an actual newline. Do not switch system input
    /// sources, read user clipboard contents, or inject values into the model.
    func typeStudyLiteral(
        _ text: String, in field: XCUIElement,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let letters = CharacterSet.letters
        var word = ""
        func finishWord() {
            guard !word.isEmpty else { return }
            field.typeText(word)
            word = ""
            // A candidate panel is exposed as a shallow, untitled AXDialog.
            // Return on the application, not the obscured editor, so XCTest
            // does not try to enumerate hundreds of candidates as alerts.
            let panel = dialogs.matching(NSPredicate(format: "label == '' OR label == nil")).firstMatch
            let state = staticTexts["editor.state"].firstMatch
            if field.identifier == "native-editor", state.exists {
                let marked = (state.value as? String)?.contains("正在输入") == true
                let length = (field.value as? String)?.utf16.count ?? -1
                if marked { typeKey(.return, modifierFlags: []) }
                let end = (field.value as? String)?.utf16.count ?? -1
                print("NATIVE_INPUT marked=\(marked) beforeCommit=\(length) afterCommit=\(end)")
            } else if panel.exists, panel.frame.height > 0, panel.frame.height <= 64 {
                typeKey(.return, modifierFlags: [])
            }
        }
        for scalar in text.unicodeScalars {
            if letters.contains(scalar) {
                word.unicodeScalars.append(scalar)
            } else {
                finishWord()
                field.typeText(String(scalar))
            }
        }
        finishWord()
        XCTAssertTrue(field.exists, "Input lost its editing target", file: file, line: line)
    }

    func submitSearchIfComposing(_ field: XCUIElement, result: XCUIElement) {
        if !result.waitForExistence(timeout: 1.5), field.exists {
            typeKey(.return, modifierFlags: [])
        }
    }

    /// Only replay an idempotent opening action if the same welcome control
    /// remains on-screen and no other sheet appeared. Never retry a save,
    /// import, deletion, or a toggle by clicking again.
    func verifyWelcomeAction(_ name: String) {
        guard name == "welcome.open" || name == "welcome.example" || name == "welcome.cloud" else { return }
        let target = descendants(matching: .any).matching(identifier: name).firstMatch
        if name == "welcome.open" {
            let panel = descendants(matching: .any).matching(identifier: "open-panel").firstMatch
            if !panel.waitForExistence(timeout: 3), target.exists, target.isEnabled, sheets.count == 0 {
                activate()
                typeKey("o", modifierFlags: .command)
            }
        } else if !target.waitForNonExistence(timeout: 2), target.exists, target.isEnabled,
            sheets.count == 0, dialogs.count == 0
        {
            activate()
            target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        }
    }
}
