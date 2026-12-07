//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import Foundation

enum AutomationPermissions {
    static func request(bundleIdentifier: String) async {
        _ = try? await JXA.run(
            """
            const target = Application(\(JXA.literal(bundleIdentifier)));
            target.running();
            return 'ok';
            """, timeout: 15)
    }
}
