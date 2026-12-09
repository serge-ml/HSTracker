//
//  OfficialBuildTests.swift
//  HSTrackerTests
//
//  Created by Francisco Moraes on 9/18/26.
//  Copyright © 2026 Benjamin Michotte. All rights reserved.
//

import XCTest
@testable import HSTracker

class OfficialBuildTests: XCTestCase {
    func testHostAppCarriesTheForkBundleIdentifier() {
        XCTAssertEqual(Bundle.main.bundleIdentifier, "io.github.serge-ml.hstrackerarena")
    }

    func testForkDisablesHearthSimTelemetry() {
        XCTAssertFalse(AppDelegate.isTelemetryEnabled)
    }
}
