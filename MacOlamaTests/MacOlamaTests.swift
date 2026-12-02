//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import MacOlama

final class MacOlamaTests: XCTestCase {
    func testProjectLoads() {
        XCTAssertEqual(ModelDescriptor.directoryName(forRepo: "org/model"), "org--model")
    }
}
