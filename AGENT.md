# QueryPattern contributor guide

Preserve both .NET 10 and .NET 11 package targets and their matching EF Core lines. Keep stable
version checks and Source Link verification intact.

## Verification

Run `dotnet tool restore`, `dotnet build -c Release -warnaserror` and
`dotnet test -c Release --no-build`. Run scripts/Test-Versioning.ps1 with PowerShell 7. The release
workflow publishes verified packages from main.

## Pull requests

Use a branch named `work/<description>` and target `main`. Dependabot may use its own branches. Keep
documentation and tests with the change. Run
`npx --yes markdownlint-cli2@0.25.0 "**/*.md" ".github/**/*.md"` before submitting. Wait for all
required checks and resolve review conversations. Leave merges, tags and production releases to the
maintainer and configured automation.
