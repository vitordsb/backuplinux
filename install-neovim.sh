#!/usr/bin/env bash

set -euo pipefail

NVIM_VERSION="${NVIM_VERSION:-stable}"
INSTALL_BASE="${NVIM_INSTALL_BASE:-$HOME/.local/opt}"
BIN_DIR="${NVIM_BIN_DIR:-$HOME/.local/bin}"

require_cmd() {
    if ! command -v "$1" >/dev/null 2>&1; then
        echo "Erro: comando obrigatorio nao encontrado: $1" >&2
        exit 1
    fi
}

detect_arch() {
    case "$(uname -m)" in
        x86_64|amd64)
            printf 'x86_64\n'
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

download_url() {
    local arch="$1"

    case "$NVIM_VERSION" in
        stable)
            printf 'https://github.com/neovim/neovim/releases/latest/download/nvim-linux-%s.tar.gz\n' "$arch"
            ;;
        nightly)
            printf 'https://github.com/neovim/neovim/releases/download/nightly/nvim-linux-%s.tar.gz\n' "$arch"
            ;;
        v*)
            printf 'https://github.com/neovim/neovim/releases/download/%s/nvim-linux-%s.tar.gz\n' "$NVIM_VERSION" "$arch"
            ;;
        *)
            echo "Use NVIM_VERSION=stable, NVIM_VERSION=nightly ou uma tag como NVIM_VERSION=v0.11.6" >&2
            exit 1
            ;;
    esac
}

main() {
    local arch url tmpdir archive extracted_dir install_dir version_label

    require_cmd curl
    require_cmd tar

    arch="$(detect_arch)"
    url="$(download_url "$arch")"
    tmpdir="$(mktemp -d)"
    archive="$tmpdir/nvim.tar.gz"
    install_dir="$INSTALL_BASE/nvim-$NVIM_VERSION-$arch"

    mkdir -p "$INSTALL_BASE" "$BIN_DIR"

    echo "Baixando Neovim de: $url"
    curl -fsSL "$url" -o "$archive"
    tar -xzf "$archive" -C "$tmpdir"

    extracted_dir="$(find "$tmpdir" -mindepth 1 -maxdepth 1 -type d -name 'nvim-*' | head -n 1)"
    if [[ -z "$extracted_dir" ]]; then
        echo "Erro: nao foi possivel localizar o diretorio extraido do Neovim." >&2
        rm -rf "$tmpdir"
        exit 1
    fi

    rm -rf "$install_dir"
    mv "$extracted_dir" "$install_dir"

    ln -sfn "$install_dir/bin/nvim" "$BIN_DIR/nvim"
    rm -rf "$tmpdir"

    version_label="$("$BIN_DIR/nvim" --version | head -n 1)"
    echo "Neovim instalado em: $install_dir"
    echo "Link criado em: $BIN_DIR/nvim"
    echo "Versao ativa: $version_label"

    case ":$PATH:" in
        *":$BIN_DIR:"*)
            ;;
        *)
            echo "AVISO: $BIN_DIR nao esta na PATH atual. Abra um novo shell ou recarregue sua .profile."
            ;;
    esac
}

main "$@"
