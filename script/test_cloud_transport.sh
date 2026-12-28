#!/bin/bash
# Local TLS, real Foundation streaming and official Git LFS interop.
# No GitHub login, installed trust anchor, global git config or external push.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
project="$PWD"
crash=0
pause_only=0
case "${1:-}" in
    --near-limit) export REVIEWPLAN_LFS_STRESS=1 ;;
    --crash) unset REVIEWPLAN_LFS_STRESS; crash=1 ;;
    --pause) unset REVIEWPLAN_LFS_STRESS; pause_only=1 ;;
    "") unset REVIEWPLAN_LFS_STRESS ;;
    *) echo "usage: $0 [--near-limit|--crash|--pause]" >&2; exit 2 ;;
esac
mkdir -p .build .evidence/Sync
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
if ! command -v git-lfs >/dev/null; then
    export PATH="$PWD/.build/transport-tools/git-lfs-3.8.1:$PATH"
fi
if [[ "$crash" == 0 && "$pause_only" == 0 ]] && ! command -v git-lfs >/dev/null; then
    echo "Git LFS is required. See Docs/Sync/Transport.md for isolated installation." >&2
    exit 2
fi

root="$(mktemp -d "$PWD/.build/transport-run.XXXXXXXX")"
service_pid=''
function cleanup_transport_run() {
    if [[ -n "$service_pid" ]]; then
        kill "$service_pid" 2>/dev/null || true
        wait "$service_pid" 2>/dev/null || true
    fi
    if [[ "$root" == "$project"/.build/transport-run.* ]]; then rm -rf -- "$root"; fi
}
trap cleanup_transport_run EXIT
export REVIEWPLAN_LOCAL_LFS_FIXTURE="$root"
export NO_PROXY=127.0.0.1,localhost
export no_proxy="$NO_PROXY"
cat > "$root/ca.conf" <<'EOF'
[req]
distinguished_name=subject
prompt=no
x509_extensions=root
[subject]
CN=ReviewPlan Loopback Test
[root]
basicConstraints=critical,CA:true,pathlen:0
keyUsage=critical,keyCertSign,cRLSign
subjectKeyIdentifier=hash
[leaf]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=IP:127.0.0.1
EOF
(
    cd "$root"
    openssl req -x509 -newkey rsa:2048 -nodes -days 1 -sha256 -config ca.conf -keyout ca.key -out ca.crt
    openssl x509 -in ca.crt -outform der -out authority.der
    openssl req -new -newkey rsa:2048 -nodes -subj /CN=127.0.0.1 -keyout leaf.key -out leaf.req
    openssl x509 -req -in leaf.req -CA ca.crt -CAkey ca.key -CAcreateserial -days 1 \
        -sha256 -extfile ca.conf -extensions leaf -out leaf.crt
) >"$root/cert.log" 2>&1 || { echo "Loopback certificate generation failed" >&2; exit 1; }
python3 -B script/test_cloud_transport_server.py "$root" &
service_pid=$!
for i in {1..600}; do
    [[ -s "$root/session.json" ]] && break
    kill -0 "$service_pid"
    sleep 0.1
done
port="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$root/session.json")"
[[ "$port" =~ ^[0-9]+$ ]]
echo "Loopback provider ready on an ephemeral TLS port"
if [[ "$crash" == 1 ]]; then
    swift build --target StudyStore --scratch-path "$root/build"
    bin="$root/build/debug"
    xcrun swiftc -parse-as-library -D DEBUG -swift-version 5 -target arm64-apple-macosx27.0 \
        -package-name ReviewPlan -I "$bin" "$bin/StudyCore.o" "$bin/StudyStore.o" \
        Tests/SyncTests/CloudTransport/FixtureTLSWire.swift script/test_cloud_transport_crash.swift \
        -o "$root/probe"
    python3 -B script/test_cloud_transport_crash.py "$root"
    exit 0
fi
if [[ "$pause_only" == 1 ]]; then
    ./script/test_sync.sh CloudTransport --filter pausingTwoObjectsFreesBothAccountSlotsAndReplacesExpiredActions
    exit 0
fi
git-lfs version
./script/test_sync.sh CloudTransport --filter nativeOriginalUploadVerifyDownloadAndCLIFixture
(
    cd "$root"
    # The only remote is a disposable local bare repo, created below.
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
    unset GIT_SSL_NO_VERIFY GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_EXEC_PATH
    export HOME="$root/home" XDG_CONFIG_HOME="$root/xdg" GIT_CONFIG_NOSYSTEM=1
    export GIT_CONFIG_GLOBAL="$root/gitconfig" GIT_TERMINAL_PROMPT=0 GIT_ALLOW_PROTOCOL=file:https
    export GIT_SSL_CAINFO="$root/ca.crt"
    mkdir -p "$HOME" "$XDG_CONFIG_HOME"
    git init -qb main --bare "$root/remote.git"
    git init -qb main "$root/native"
    git -C native config user.email fixture@example.invalid
    git -C native config user.name ReviewPlan
    file='资料/附件/原件 [a]*?.dat'
    cp native.gitattributes native/.gitattributes
    mkdir -p native/资料/附件
    cp native.pointer "native/$file"
    git -C native lfs pointer --check --strict --file="$file"
    git -C native check-attr filter -- "$file" | grep -q 'filter: lfs$'
    git -C native check-attr filter -- '资料/附件/原件 abcd.dat' | grep -q 'filter: unspecified$'
    git -C native add --all
    git -C native commit -qm "Synthetic native upload"
    git -C native remote add origin "$root/remote.git"
    git -C native push -q origin main
    git clone -q --no-checkout "$root/remote.git" reader
    cd reader
    git config user.email fixture@example.invalid
    git config user.name ReviewPlan
    git config core.quotepath false
    git config lfs.url "https://127.0.0.1:$port/cli"
    git config http.sslCAInfo "$root/ca.crt"
    git config lfs.locksverify false
    git config credential.helper '!f() { echo username=x-access-token; echo password=fixture-only-no-credential; }; f'
    git config "lfs.https://127.0.0.1:$port/cli.access" basic
    git lfs install --local
    GIT_LFS_SKIP_SMUDGE=1 git checkout -q main
    git lfs pull
    cmp -- "$file" "$root/original.dat"
    git lfs fsck
    printf "Official Git LFS round trip with ReviewPlan\n" > "$file"
    cp "$file" "$root/cli-original.dat"
    git add --all
    git commit -qm "Synthetic Git LFS upload"
    git lfs push origin main
    git push -q origin main
    git show "HEAD:$file" > "$root/cli.pointer"
    git lfs pointer --check --strict --file="$root/cli.pointer"
)
REVIEWPLAN_CLI_ROUNDTRIP=1 ./script/test_sync.sh CloudTransport --skip-build --filter CloudCLIImportTests
./script/test_sync.sh CloudTransport --skip-build --filter CloudTLSTests --skip nativeOriginalUploadVerifyDownloadAndCLIFixture
echo "Native HTTPS, direct Git LFS pull/push and native re-import passed."
