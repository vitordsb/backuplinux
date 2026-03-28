#!/usr/bin/env bash

set -euo pipefail

DRY_RUN="${DRY_RUN:-0}"
NODE_VERSION="${NODE_VERSION:-}"
NODE_MAJOR="${NODE_MAJOR:-24}"
NODE_INSTALL_BASE="${NODE_INSTALL_BASE:-$HOME/.local/opt}"
BIN_DIR="${NODE_BIN_DIR:-$HOME/.local/bin}"
PNPM_VERSION="${PNPM_VERSION:-latest}"
YARN_VERSION="${YARN_VERSION:-stable}"
BUN_VERSION="${BUN_VERSION:-latest}"
BUN_INSTALL_DIR="${BUN_INSTALL_DIR:-$HOME/.bun}"

require_cmd() {
    if ! command -v "$1" >/dev/null 2>&1; then
        echo "Erro: comando obrigatorio nao encontrado: $1" >&2
        exit 1
    fi
}

run_cmd() {
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run]'
        printf ' %q' "$@"
        printf '\n'
        return
    fi

    "$@"
}

detect_arch() {
    case "$(uname -m)" in
        x86_64|amd64)
            printf 'x64\n'
            ;;
        aarch64|arm64)
            printf 'arm64\n'
            ;;
        *)
            echo "Arquitetura nao suportada: $(uname -m)" >&2
            exit 1
            ;;
    esac
}

resolve_node_version() {
    if [[ -n "$NODE_VERSION" ]]; then
        printf '%s\n' "$NODE_VERSION"
        return
    fi

    python3 - "$NODE_MAJOR" <<'PY'
import json
import sys
import urllib.request

major = sys.argv[1]
with urllib.request.urlopen("https://nodejs.org/dist/index.json") as response:
    releases = json.load(response)

prefix = f"v{major}."
for release in releases:
    version = release.get("version", "")
    if version.startswith(prefix):
        print(version)
        break
else:
    raise SystemExit(f"Nenhuma release encontrada para Node.js {major}.x")
PY
}

sync_node_binaries() {
    local install_dir="$1"
    local binary

    mkdir -p "$BIN_DIR"
    for binary in node npm npx corepack; do
        if [[ -x "$install_dir/bin/$binary" ]]; then
            ln -sfn "$install_dir/bin/$binary" "$BIN_DIR/$binary"
        fi
    done
}

ensure_corepack() {
    if [[ -x "$BIN_DIR/corepack" ]]; then
        return
    fi

    echo "Corepack nao veio com o Node atual. Instalando via npm."
    run_cmd "$BIN_DIR/npm" install -g corepack
}

install_node() {
    local version="$1"
    local arch="$2"
    local tmpdir archive checksums install_dir release_base

    release_base="node-$version-linux-$arch"
    tmpdir="$(mktemp -d)"
    archive="$tmpdir/$release_base.tar.xz"
    checksums="$tmpdir/SHASUMS256.txt"
    install_dir="$NODE_INSTALL_BASE/$release_base"

    mkdir -p "$NODE_INSTALL_BASE" "$BIN_DIR"

    echo "==> Instalando Node.js $version"
    run_cmd curl -fsSL "https://nodejs.org/dist/$version/$release_base.tar.xz" -o "$archive"
    run_cmd curl -fsSL "https://nodejs.org/dist/$version/SHASUMS256.txt" -o "$checksums"

    if [[ "$DRY_RUN" -eq 0 ]]; then
        (
            cd "$tmpdir"
            grep " $release_base.tar.xz\$" "$checksums" | sha256sum -c -
        )
    fi

    run_cmd tar -xJf "$archive" -C "$tmpdir"

    if [[ "$DRY_RUN" -eq 0 ]]; then
        rm -rf "$install_dir"
        mv "$tmpdir/$release_base" "$install_dir"
        sync_node_binaries "$install_dir"
    fi

    rm -rf "$tmpdir"
}

install_package_managers() {
    echo "==> Configurando npm, pnpm e yarn"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] %q %q %q %q %q\n' "$BIN_DIR/npm" "config" "set" "prefix" "$HOME/.local"
        printf '[dry-run] %q %q %q %q\n' "$BIN_DIR/corepack" "enable" "--install-directory" "$BIN_DIR"
        printf '[dry-run] %q %q %q %q\n' "$BIN_DIR/corepack" "install" "--global" "pnpm@$PNPM_VERSION"
        printf '[dry-run] %q %q %q %q\n' "$BIN_DIR/corepack" "install" "--global" "yarn@$YARN_VERSION"
        return
    fi

    "$BIN_DIR/npm" config set prefix "$HOME/.local"
    ensure_corepack
    "$BIN_DIR/corepack" enable --install-directory "$BIN_DIR"
    "$BIN_DIR/corepack" install --global "pnpm@$PNPM_VERSION"
    "$BIN_DIR/corepack" install --global "yarn@$YARN_VERSION"
}

normalize_bun_version_arg() {
    if [[ "$BUN_VERSION" == "latest" ]]; then
        printf '\n'
        return
    fi

    case "$BUN_VERSION" in
        bun-v*)
            printf '%s\n' "$BUN_VERSION"
            ;;
        v*)
            printf 'bun-%s\n' "$BUN_VERSION"
            ;;
        *)
            printf 'bun-v%s\n' "$BUN_VERSION"
            ;;
    esac
}

install_bun() {
    local bun_arg

    echo "==> Instalando Bun"
    bun_arg="$(normalize_bun_version_arg)"

    mkdir -p "$BIN_DIR"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        if [[ -n "$bun_arg" ]]; then
            printf '[dry-run] env BUN_INSTALL=%q bash -lc %q\n' "$BUN_INSTALL_DIR" "curl -fsSL https://bun.com/install | bash -s \"$bun_arg\""
        else
            printf '[dry-run] env BUN_INSTALL=%q bash -lc %q\n' "$BUN_INSTALL_DIR" "curl -fsSL https://bun.com/install | bash"
        fi
        return
    fi

    if [[ -n "$bun_arg" ]]; then
        BUN_INSTALL="$BUN_INSTALL_DIR" bash -lc "curl -fsSL https://bun.com/install | bash -s \"$bun_arg\""
    else
        BUN_INSTALL="$BUN_INSTALL_DIR" bash -lc "curl -fsSL https://bun.com/install | bash"
    fi

    if [[ -x "$BUN_INSTALL_DIR/bin/bun" ]]; then
        ln -sfn "$BUN_INSTALL_DIR/bin/bun" "$BIN_DIR/bun"
    fi

    if [[ -x "$BUN_INSTALL_DIR/bin/bunx" ]]; then
        ln -sfn "$BUN_INSTALL_DIR/bin/bunx" "$BIN_DIR/bunx"
    fi
}

main() {
    local arch node_version

    require_cmd curl
    require_cmd tar
    require_cmd sha256sum
    require_cmd python3
    require_cmd bash

    arch="$(detect_arch)"
    node_version="$(resolve_node_version)"

    install_node "$node_version" "$arch"
    install_package_managers
    install_bun

    if [[ "$DRY_RUN" -eq 0 ]]; then
        echo "Node ativo: $("$BIN_DIR/node" --version)"
        echo "npm ativo: $("$BIN_DIR/npm" --version)"
        echo "pnpm ativo: $("$BIN_DIR/pnpm" --version)"
        echo "yarn ativo: $("$BIN_DIR/yarn" --version)"
        echo "bun ativo: $("$BIN_DIR/bun" --version)"
    fi
}

main "$@"
