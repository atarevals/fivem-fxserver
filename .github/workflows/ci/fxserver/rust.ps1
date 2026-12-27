# Runs only when the repository has a Cargo.lock outside its submodules.
# The target directory sits in .build-cache, and the source times set by BuildState.psm1 suit cargo as well as MSBuild,
# so crates and dependencies that did not change are not compiled again.
$env:CARGO_TARGET_DIR = "$env:ROOT_REPO\.build-cache\cargo"
foreach ($lock in $env:RUST_WORKSPACES -split ';') {
    cargo build --release --locked --manifest-path (Join-Path $env:ROOT_REPO ($lock -replace 'Cargo\.lock$', 'Cargo.toml'))
    if ($LASTEXITCODE) { throw "cargo build failed for $lock" }
}
