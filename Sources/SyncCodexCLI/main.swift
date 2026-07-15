import SyncCodexCore

let arguments = Array(CommandLine.arguments.dropFirst())

if arguments == ["--version"] || arguments == ["version"] {
    print("sync-codex \(SyncCodexVersion.current)")
} else {
    print(
        """
        sync-codex \(SyncCodexVersion.current)

        Phase 0 commands are being implemented. See docs/phase0-progress.md.
        """
    )
}

