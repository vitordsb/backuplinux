#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="$SCRIPT_DIR/backup.conf"
AUTO_CONFIRM="${AUTO_CONFIRM:-0}"
BACKUP_DATA_DIR="$SCRIPT_DIR/backup-data"
BACKUP_HOME_DIR="$BACKUP_DATA_DIR/home"
PRIVATE_DIR="$BACKUP_DATA_DIR/private"
SYSTEM_DIR="$BACKUP_DATA_DIR/system"

DOTFILES=(
    ".profile"
    ".gitconfig"
    ".config/nvim"
    ".config/fish"
    ".local/share/fonts"
    ".config/neofetch"
)

HOME_PATHS=()
PROJECT_ROOTS=()

SENSITIVE_PATHS=()

if [[ -f "$CONFIG_FILE" ]]; then
    # shellcheck source=/dev/null
    source "$CONFIG_FILE"
fi

require_cmd() {
    if ! command -v "$1" >/dev/null 2>&1; then
        echo "Erro: comando obrigatorio nao encontrado: $1" >&2
        exit 1
    fi
}

append_nested_path_exclude() {
    local parent_path="$1"
    local nested_path="$2"
    local -n rsync_args_ref="$3"
    local rel_path

    if [[ "$nested_path" != "$parent_path" && "$nested_path" == "$parent_path/"* ]]; then
        rel_path="${nested_path#"$parent_path"/}"
        rsync_args_ref+=(--exclude="/$rel_path")
    fi
}

restore_entry() {
    local rel_path="$1"
    local source_path="$BACKUP_HOME_DIR/$rel_path"
    local dest_path="$HOME/$rel_path"

    if [[ ! -e "$source_path" ]]; then
        echo "AVISO: backup nao encontrado para $rel_path. Pulando."
        return
    fi

    mkdir -p "$(dirname "$dest_path")"

    if [[ -d "$source_path" && ! -L "$source_path" ]]; then
        mkdir -p "$dest_path"
        rsync -a --delete "$source_path/" "$dest_path/"
    else
        rsync -a "$source_path" "$dest_path"
    fi

    echo "Restaurado: $rel_path"
}

# Restaura um HOME_PATH (ex: Desktop) protegendo a pasta do proprio backup
# quando ela estiver dentro do destino restaurado.
restore_home_entry() {
    local rel_path="$1"
    local source_path="$BACKUP_HOME_DIR/$rel_path"
    local dest_path="$HOME/$rel_path"

    if [[ ! -e "$source_path" ]]; then
        echo "AVISO: backup nao encontrado para $rel_path. Pulando."
        return
    fi

    mkdir -p "$dest_path"

    local rsync_args=(-a --delete)
    append_nested_path_exclude "$dest_path" "$SCRIPT_DIR" rsync_args

    rsync "${rsync_args[@]}" "$source_path/" "$dest_path/"
    echo "Restaurado: $rel_path"
}

restore_sensitive_entry() {
    local rel_path="$1"
    local source_path="$PRIVATE_DIR/$rel_path"
    local dest_path="$HOME/$rel_path"

    if [[ ! -e "$source_path" ]]; then
        echo "AVISO: backup sensivel nao encontrado para $rel_path. Pulando."
        return
    fi

    mkdir -p "$(dirname "$dest_path")"

    if [[ -d "$source_path" && ! -L "$source_path" ]]; then
        mkdir -p "$dest_path"
        rsync -a --delete "$source_path/" "$dest_path/"
    else
        rsync -a "$source_path" "$dest_path"
    fi

    if [[ "$rel_path" == ".ssh" ]]; then
        chmod 700 "$dest_path"
        find "$dest_path" -type d -exec chmod 700 {} +
        find "$dest_path" -type f -name '*.pub' -exec chmod 644 {} +
        find "$dest_path" -type f \( -name 'known_hosts' -o -name 'known_hosts.old' -o -name 'config' \) -exec chmod 600 {} +
        find "$dest_path" -type f ! -name '*.pub' ! -name 'known_hosts' ! -name 'known_hosts.old' ! -name 'config' -exec chmod 600 {} +
    fi

    if [[ "$rel_path" == ".gnupg" ]]; then
        chmod 700 "$dest_path"
        find "$dest_path" -type d -exec chmod 700 {} +
        find "$dest_path" -type f -exec chmod 600 {} +
    fi

    echo "Restaurado sensivel: $rel_path"
}

main() {
    local rel_path reply

    require_cmd rsync

    echo "Restaurando dotfiles em $HOME"
    echo "Isso vai sobrescrever os itens listados em backup.conf."
    if [[ "$AUTO_CONFIRM" -ne 1 ]]; then
        read -r -p "Tem certeza? (s/n) " reply

        if [[ ! "$reply" =~ ^[Ss]$ ]]; then
            exit 1
        fi
    fi

    for rel_path in "${DOTFILES[@]}"; do
        restore_entry "$rel_path"
    done

    for rel_path in "${HOME_PATHS[@]}"; do
        restore_home_entry "$rel_path"
    done

    if [[ "${#SENSITIVE_PATHS[@]}" -gt 0 ]]; then
        for rel_path in "${SENSITIVE_PATHS[@]}"; do
            restore_sensitive_entry "$rel_path"
        done
    fi

    echo
    echo "Dotfiles restaurados."

    if [[ -f "$SYSTEM_DIR/apt-manual-restore.txt" ]]; then
        echo "Pacotes manuais prontos para restore em: $SYSTEM_DIR/apt-manual-restore.txt"
        echo "Em distros baseadas em Ubuntu, voce pode reinstalar com:"
        echo "sudo apt update && xargs -a \"$SYSTEM_DIR/apt-manual-restore.txt\" sudo apt install -y"
    fi

    if [[ -f "$SYSTEM_DIR/neovim-version.txt" ]]; then
        echo "Neovim salvo no backup: $(<"$SYSTEM_DIR/neovim-version.txt")"
        echo "Instale pelo release oficial com:"
        echo "NVIM_VERSION=\$(awk '{print \$2}' \"$SYSTEM_DIR/neovim-version.txt\") \"$SCRIPT_DIR/install-neovim.sh\""
    fi
}

main "$@"
