// A small assertion adapter for Apple Command Line Tools installations
// without XCTest.framework. Full Xcode uses the original XCTest via swift test.
import Foundation

open class XCTestCase {
    public init() {}
}

public enum CLTTestResult {
    public private(set) static var failures = 0

    public static func fail(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        failures += 1
        FileHandle.standardError.write(Data("\(file):\(line): \(message)\n".utf8))
    }
}

public func XCTFail(_ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    CLTTestResult.fail(message, file: file, line: line)
}

public func XCTAssertTrue(_ expression: @autoclosure () throws -> Bool, _ message: String = "",
                          file: StaticString = #filePath, line: UInt = #line) {
    do {
        if try !expression() { XCTFail("XCTAssertTrue. " + message, file: file, line: line) }
    } catch { XCTFail(error.localizedDescription, file: file, line: line) }
}

public func XCTAssertFalse(_ expression: @autoclosure () throws -> Bool, _ message: String = "",
                           file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(try !expression(), message, file: file, line: line)
}

public func XCTAssertNil<T>(_ value: @autoclosure () throws -> T?, _ message: String = "",
                            file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(try value() == nil, message, file: file, line: line)
}

public func XCTAssertNotNil<T>(_ value: @autoclosure () throws -> T?, _ message: String = "",
                               file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(try value() != nil, message, file: file, line: line)
}

public func XCTAssertEqual<T: Equatable>(_ lhs: @autoclosure () throws -> T, _ rhs: @autoclosure () throws -> T,
                                         _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    do {
        let left = try lhs(), right = try rhs()
        if left != right { XCTFail("Expected \(right), received \(left). " + message, file: file, line: line) }
    } catch { XCTFail(error.localizedDescription, file: file, line: line) }
}

public func XCTAssertThrowsError<T>(_ value: @autoclosure () throws -> T, _ message: String = "",
                                    file: StaticString = #filePath, line: UInt = #line,
                                    _ handler: (Error) -> Void = { _ in }) {
    do {
        _ = try value()
        XCTFail("Expected an error. " + message, file: file, line: line)
    } catch { handler(error) }
}

public func XCTUnwrap<T>(_ value: @autoclosure () throws -> T?, _ message: String = "",
                         file: StaticString = #filePath, line: UInt = #line) throws -> T {
    guard let result = try value() else {
        XCTFail("Expected a value. " + message, file: file, line: line)
        throw CocoaError(.coderValueNotFound)
    }
    return result
}

public func XCTAssertNotEqual<T: Equatable>(_ lhs: @autoclosure () throws -> T, _ rhs: @autoclosure () throws -> T,
                                            _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(try lhs() != rhs(), message, file: file, line: line)
}
