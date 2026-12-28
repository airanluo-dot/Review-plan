#!/bin/bash
# Compile only the original Windows downloader source and its DownloadTail
# fixture on this Mac. The original checkout and its projects stay untouched.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
project="$PWD"
reference="${1:?Provide the path to the DropSpace checkout}"
revision=762419298d939f7a2584fac7dfa941e5ec52ef2a
mkdir -p .build
root="$(mktemp -d "$project/.build/transport-reference.XXXXXXXX")"
trap 'if [[ "$root" == "$project"/.build/transport-reference.* ]]; then rm -rf -- "$root"; fi' EXIT
git -C "$reference" cat-file -e "$revision^{commit}"
# Load precisely these source files from the fixed commit. No original
# packaging targets, plugins, git hooks, global settings or app entry points.
git -C "$reference" ls-tree -r --name-only "$revision" -- \
    src/DropSpace.Core/Downloads \
    src/DropSpace.Core/Abstractions/IRecentItemsService.cs \
    src/DropSpace.Core/Policies/PayloadPathPolicy.cs \
    src/DropSpace.Core/Models/{DomainModels,RecentItems}.cs \
    src/DropSpace.Infrastructure/Storage/{ReparseSafeFileOpen,ReparseSafePathPolicy,FileFingerprint}.cs \
    src/DropSpace.Infrastructure/Downloads \
    tests/DropSpace.DownloadTail/{Program,RetryCheck}.cs | while IFS= read -r path; do
        case "$path" in
            *.cs) git -C "$reference" show "$revision:$path" > "$root/$(basename "$path")" ;;
        esac
    done
cat > "$root/Reference.csproj" <<'EOF'
<Project Sdk="Microsoft.NET.Sdk.Web">
  <PropertyGroup>
    <TargetFramework>net10.0</TargetFramework>
    <LangVersion>14.0</LangVersion>
    <ImplicitUsings>enable</ImplicitUsings>
    <Nullable>enable</Nullable>
  </PropertyGroup>
</Project>
EOF
if [ -x "$PWD/.build/transport-tools/dotnet-sdk/dotnet" ]; then
    export DOTNET_ROOT="$PWD/.build/transport-tools/dotnet-sdk"
    export PATH="$DOTNET_ROOT:$PATH"
fi
export HOME="$root/home" DOTNET_CLI_HOME="$root/home" TMPDIR="$root/temp"
export NUGET_PACKAGES="$root/packages" DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
export DOTNET_GENERATE_ASPNET_CERTIFICATE=false DOTNET_SKIP_ASPNETCORE_INSTALL=true
export NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost
mkdir -p "$HOME" "$TMPDIR"
echo "DropSpace Windows engine $revision"
uname -sm
dotnet --version
dotnet run --project "$root/Reference.csproj" -c Release --disable-build-servers
# Replace only the temporary test entry point. The pinned production sources
# are identical for the original regression and the cross-language comparison.
cp "$project/script/test_cloud_transport_compare.cs" "$root/Program.cs"
dotnet run --project "$root/Reference.csproj" -c Release --disable-build-servers --no-restore
