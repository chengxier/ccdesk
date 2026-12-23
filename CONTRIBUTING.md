# Working on VelaDesk

Use macOS 13+ and Swift 6. Run `swift test` and `bash Scripts/package-app.sh` from the project root. Inspect the resulting bundle with `codesign --verify --strict "dist/Computer Use.app"`.

For input-routing changes, use [Window Bench](Acceptance/WindowBench/README.md) and record the target and neighboring counters, foreground app, and physical pointer before and after. Test an ambiguous match and a user stop. For preview changes, include a short recording with synthetic content and check dragging, handoff and client switching.

The live harness requires a local control pairing and can send real input. Read the script first and use a dedicated test desktop. A successful unit suite alone does not exercise macOS permissions or every third-party app.

Keep pull and merge requests focused. Include the macOS and toolchain versions, the original symptom, the change and the checks you ran. Redact local paths and keep secrets, private captures and signed builds out of Git. For security issues follow [SECURITY.md](SECURITY.md).
