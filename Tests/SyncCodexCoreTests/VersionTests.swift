import Testing
@testable import SyncCodexCore

@Test func versionIsNotEmpty() {
    #expect(!SyncCodexVersion.current.isEmpty)
}

