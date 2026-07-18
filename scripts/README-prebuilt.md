# sync-codex prebuilt macOS release

This archive is CPU-specific. Before installation, verify the archive sidecar on the receiving Mac:

```bash
shasum -a 256 -c sync-codex-*.tar.gz.sha256
tar -xzf sync-codex-*.tar.gz
cd sync-codex-*-macos-*
```

Install the checksummed binary and dashboard resource bundle into `~/bin`:

```bash
./install-prebuilt.sh
~/bin/sync-codex --version
```

To use another install directory:

```bash
./install-prebuilt.sh --prefix /ABSOLUTE/INSTALL/DIRECTORY
```

The installer verifies the binary and all three dashboard resources before atomically replacing the installed files. If this Mac has a different CPU architecture, build a matching archive on that architecture instead.
