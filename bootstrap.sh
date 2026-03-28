#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKUP_DATA_DIR="$SCRIPT_DIR/backup-data"
SYSTEM_DIR="$BACKUP_DATA_DIR/system"
PROJECTS_DIR="$BACKUP_DATA_DIR/projects"
MYSQL_DIR="$BACKUP_DATA_DIR/mysql"

# ---------------------------------------------------------------------------
# Variaveis com valores padrao (sobrescritos pelo arquivo de conf)
# ---------------------------------------------------------------------------

AUTO_CONFIRM=0
DRY_RUN=0
TARGET_HOME="${TARGET_HOME:-$HOME}"

INSTALL_NEOVIM=1
RESTORE_DOTFILES=1
RESTORE_PROJECTS=1
INSTALL_JAVASCRIPT_TOOLCHAIN=1
INSTALL_PYTHON=1
INSTALL_PHP=1
INSTALL_JAVA=1
INSTALL_MYSQL=1
INSTALL_DOCKER=1
INSTALL_VIRTUALBOX=0

MYSQL_ROOT_USER="root"
MYSQL_ROOT_HOST="localhost"
MYSQL_ROOT_PASSWORD="senha123"

NODE_VERSION=""
NODE_MAJOR="24"
PNPM_VERSION="latest"
YARN_VERSION="stable"
BUN_VERSION="latest"

# apt-specific
INSTALL_APT_PACKAGES=1
INSTALL_WEB_DEV_APT_PACKAGES=1
WEB_DEV_APT_PACKAGES=()
PYTHON_APT_PACKAGES=()
PHP_APT_PACKAGES=()
JAVA_APT_PACKAGES=()
MYSQL_APT_PACKAGES=()
DOCKER_APT_PACKAGES=()
VIRTUALBOX_APT_PACKAGES=()
APT_RESTORE_FILE="$SYSTEM_DIR/apt-manual-restore.txt"
APT_INSTALLABLE_FILE="$SYSTEM_DIR/apt-installable-on-target.txt"
APT_UNAVAILABLE_FILE="$SYSTEM_DIR/apt-unavailable-on-target.txt"

# dnf-specific
INSTALL_WEB_DEV_DNF_PACKAGES=1
WEB_DEV_DNF_PACKAGES=()
PYTHON_DNF_PACKAGES=()
PHP_DNF_PACKAGES=()
JAVA_DNF_PACKAGES=()
MYSQL_DNF_PACKAGES=()
DOCKER_DNF_PACKAGES=()
VIRTUALBOX_DNF_PACKAGES=()

# Caminhos compartilhados
NVIM_VERSION_FILE="$SYSTEM_DIR/neovim-version.txt"
LOGIN_SHELL_FILE="$SYSTEM_DIR/login-shell.txt"
PROJECTS_ROOTS_FILE="$PROJECTS_DIR/roots.tsv"
BOOTSTRAP_UNAVAILABLE_FILE="$SYSTEM_DIR/bootstrap-unavailable.txt"

# ---------------------------------------------------------------------------
# Ajuda
# ---------------------------------------------------------------------------

usage() {
    cat <<'EOF'
Uso: ./bootstrap.sh [opcoes]

Opcoes:
  --yes                 Executa sem pedir confirmacao
  --dry-run             Mostra os passos sem executar
  --skip-apt            Nao reinstala os pacotes do apt salvos no backup (distros apt)
  --skip-neovim         Nao instala o Neovim oficial
  --skip-dotfiles       Nao restaura os dotfiles
  --skip-projects       Nao restaura os projetos
  --skip-dev-packages   Nao instala o bloco base de pacotes de desenvolvimento
  --skip-python         Nao instala a stack Python
  --skip-php            Nao instala a stack PHP
  --skip-java           Nao instala Java 17
  --skip-mysql          Nao instala/configura MySQL
  --skip-docker         Nao instala/configura Docker
  --skip-javascript     Nao instala Node.js, npm, pnpm, yarn e bun
  --skip-virtualbox     Nao instala o VirtualBox
  --target-home DIR     Restaura os projetos para outro home
  --help                Mostra esta ajuda
EOF
}

# ---------------------------------------------------------------------------
# Deteccao de distro e menu
# ---------------------------------------------------------------------------

detect_distro() {
    [[ -r /etc/os-release ]] || { echo "unknown"; return; }
    local id id_like
    id="$(. /etc/os-release && echo "${ID:-}")"
    id_like="$(. /etc/os-release && echo "${ID_LIKE:-}")"
    case "$id" in
        pop)       echo "popos"  ;;
        ubuntu)    echo "ubuntu" ;;
        linuxmint) echo "mint"   ;;
        zorin)     echo "zorin"  ;;
        fedora)    echo "fedora" ;;
        *)
            if [[ "$id_like" == *ubuntu* || "$id_like" == *debian* ]]; then
                echo "ubuntu"
            else
                echo "unknown"
            fi
            ;;
    esac
}

distro_label() {
    case "$1" in
        mint)   echo "Linux Mint" ;;
        ubuntu) echo "Ubuntu"     ;;
        popos)  echo "Pop!_OS"    ;;
        zorin)  echo "Zorin OS"   ;;
        fedora) echo "Fedora"     ;;
        *)      echo "Desconhecida" ;;
    esac
}

distro_to_choice() {
    case "$1" in
        mint)   echo "1" ;;
        ubuntu) echo "2" ;;
        popos)  echo "3" ;;
        zorin)  echo "4" ;;
        fedora) echo "5" ;;
        *)      echo ""  ;;
    esac
}

show_menu() {
    printf '\n'
    printf '  ╔══════════════════════════════════════╗\n'
    printf '  ║       Backup Linux — Bootstrap       ║\n'
    printf '  ╚══════════════════════════════════════╝\n'
    printf '\n'
    printf '  Selecione a distribuição que está sendo configurada:\n'
    printf '\n'
    printf '  1)  Linux Mint\n'
    printf '  2)  Ubuntu\n'
    printf '  3)  Pop!_OS\n'
    printf '  4)  Zorin OS\n'
    printf '  5)  Fedora\n'
    printf '  0)  Cancelar\n'
    printf '\n'
}

read_choice() {
    local choice
    while true; do
        read -r -p "  Escolha (0-5): " choice
        case "$choice" in
            [0-5]) printf '%s\n' "$choice"; return ;;
            *) printf '  Opcao invalida. Tente novamente.\n' ;;
        esac
    done
}

choose_distro() {
    local detected choice label reply

    detected="$(detect_distro)"

    if [[ -n "$detected" && "$detected" != "unknown" ]]; then
        label="$(distro_label "$detected")"
        printf '\n  Distro detectada: %s\n' "$label"
        read -r -p "  Confirmar e continuar? (s/n): " reply
        if [[ "$reply" =~ ^[Ss]$ ]]; then
            choice="$(distro_to_choice "$detected")"
        else
            show_menu
            choice="$(read_choice)"
        fi
    else
        show_menu
        choice="$(read_choice)"
    fi

    printf '\n'
    printf '%s\n' "$choice"
}

# ---------------------------------------------------------------------------
# Funcoes comuns (usadas por ambos os bootstraps)
# ---------------------------------------------------------------------------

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

append_warning() {
    [[ "$DRY_RUN" -eq 1 ]] && return
    mkdir -p "$SYSTEM_DIR"
    printf '%s\n' "$1" >>"$BOOTSTRAP_UNAVAILABLE_FILE"
}

confirm_or_exit() {
    local reply
    [[ "$AUTO_CONFIRM" -eq 1 ]] && return
    read -r -p "$1 (s/n) " reply
    [[ "$reply" =~ ^[Ss]$ ]] || { echo "Bootstrap cancelado."; exit 1; }
}

escape_sql_string() {
    printf "%s" "$1" | sed "s/'/''/g"
}

install_javascript_toolchain() {
    if [[ "$INSTALL_JAVASCRIPT_TOOLCHAIN" -ne 1 ]]; then
        echo "==> Pulando toolchain JavaScript"
        return
    fi

    echo "==> Instalando toolchain JavaScript"
    DRY_RUN="$DRY_RUN" \
    NODE_VERSION="$NODE_VERSION" \
    NODE_MAJOR="$NODE_MAJOR" \
    PNPM_VERSION="$PNPM_VERSION" \
    YARN_VERSION="$YARN_VERSION" \
    BUN_VERSION="$BUN_VERSION" \
    "$SCRIPT_DIR/install-javascript-toolchain.sh"
}

install_saved_neovim() {
    if [[ "$INSTALL_NEOVIM" -ne 1 ]]; then
        echo "==> Pulando instalacao do Neovim"
        return
    fi

    local nvim_version="stable"
    [[ -f "$NVIM_VERSION_FILE" ]] && nvim_version="$(awk '{print $2}' "$NVIM_VERSION_FILE")"

    echo "==> Instalando Neovim oficial ($nvim_version)"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] NVIM_VERSION=%q %q\n' "$nvim_version" "$SCRIPT_DIR/install-neovim.sh"
        return
    fi

    NVIM_VERSION="$nvim_version" "$SCRIPT_DIR/install-neovim.sh"
}

restore_login_shell() {
    local saved_shell saved_shell_name target_shell current_shell

    [[ -f "$LOGIN_SHELL_FILE" ]] || return

    saved_shell="$(<"$LOGIN_SHELL_FILE")"
    [[ -n "$saved_shell" ]] || return

    if [[ -x "$saved_shell" ]]; then
        target_shell="$saved_shell"
    else
        saved_shell_name="$(basename "$saved_shell")"
        target_shell="$(command -v "$saved_shell_name" || true)"
    fi

    if [[ -z "${target_shell:-}" ]]; then
        echo "AVISO: shell salvo no backup nao esta disponivel: $saved_shell"
        append_warning "Shell indisponivel no target: $saved_shell"
        return
    fi

    current_shell="$(getent passwd "$USER" | cut -d: -f7 || true)"
    if [[ "$current_shell" == "$target_shell" ]]; then
        echo "==> Shell padrao ja esta configurado: $target_shell"
        return
    fi

    echo "==> Restaurando shell padrao do usuario: $target_shell"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] sudo chsh -s %q %q\n' "$target_shell" "$USER"
        return
    fi

    run_cmd sudo chsh -s "$target_shell" "$USER"
    echo "AVISO: faca logout/login para usar o shell padrao restaurado."
}

restore_dotfiles() {
    if [[ "$RESTORE_DOTFILES" -ne 1 ]]; then
        echo "==> Pulando restore dos dotfiles"
        return
    fi

    echo "==> Restaurando dotfiles"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] AUTO_CONFIRM=1 %q\n' "$SCRIPT_DIR/install.sh"
        return
    fi

    AUTO_CONFIRM=1 "$SCRIPT_DIR/install.sh"
}

restore_projects() {
    if [[ "$RESTORE_PROJECTS" -ne 1 ]]; then
        echo "==> Pulando restore dos projetos"
        return
    fi

    if [[ ! -f "$PROJECTS_ROOTS_FILE" ]]; then
        echo "==> Nenhum backup de projetos encontrado"
        return
    fi

    echo "==> Restaurando projetos em $TARGET_HOME"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] AUTO_CONFIRM=1 TARGET_HOME=%q %q\n' \
            "$TARGET_HOME" "$SCRIPT_DIR/restore-projects.sh"
        return
    fi

    AUTO_CONFIRM=1 TARGET_HOME="$TARGET_HOME" "$SCRIPT_DIR/restore-projects.sh"
}

import_mysql_dumps() {
    if [[ "${INSTALL_MYSQL:-1}" -ne 1 ]]; then
        return
    fi

    local mysql_dir="$MYSQL_DIR"
    [[ -d "$mysql_dir" ]] || return

    local sql_count
    sql_count=$(find "$mysql_dir" -maxdepth 1 -name '*.sql' 2>/dev/null | wc -l)

    if [[ "$sql_count" -eq 0 ]]; then
        echo "==> Nenhum dump MySQL encontrado para importar"
        return
    fi

    echo "==> Importando $sql_count banco(s) MySQL do backup"

    local mysql_args=() sql_file db_name
    [[ -n "${MYSQL_ROOT_USER:-}" ]] && mysql_args+=(-u "$MYSQL_ROOT_USER")
    [[ -n "${MYSQL_ROOT_PASSWORD:-}" ]] && mysql_args+=(-p"$MYSQL_ROOT_PASSWORD")

    while IFS= read -r -d '' sql_file; do
        db_name="$(basename "$sql_file" .sql)"
        echo "Importando banco: $db_name"

        if [[ "$DRY_RUN" -eq 1 ]]; then
            printf '[dry-run] mysql %s < %q\n' "${mysql_args[*]:-}" "$sql_file"
            continue
        fi

        if mysql "${mysql_args[@]}" <"$sql_file" 2>/dev/null; then
            echo "OK: $db_name"
        else
            echo "AVISO: falha ao importar $db_name"
            append_warning "Falha ao importar banco MySQL: $db_name"
        fi
    done < <(find "$mysql_dir" -maxdepth 1 -name '*.sql' -print0 | sort -z)
}

restore_hosts_entries() {
    local saved_hosts="$SYSTEM_DIR/hosts"
    [[ -f "$saved_hosts" ]] || return

    echo "==> Restaurando entradas customizadas do /etc/hosts"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] Adicionar entradas novas de %q ao /etc/hosts\n' "$saved_hosts"
        return
    fi

    local added=0 line
    while IFS= read -r line; do
        [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
        if ! grep -qxF "$line" /etc/hosts 2>/dev/null; then
            printf '%s\n' "$line" | sudo tee -a /etc/hosts >/dev/null
            echo "  + $line"
            added=$(( added + 1 ))
        fi
    done <"$saved_hosts"

    if [[ "$added" -gt 0 ]]; then
        echo "$added entrada(s) adicionada(s) ao /etc/hosts"
    else
        echo "Nenhuma entrada nova para adicionar ao /etc/hosts"
    fi
}

restore_docker_daemon() {
    local saved_daemon="$SYSTEM_DIR/docker-daemon.json"
    [[ -f "$saved_daemon" ]] || return

    echo "==> Restaurando configuracao do daemon Docker"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] sudo cp %q /etc/docker/daemon.json && sudo systemctl restart docker\n' \
            "$saved_daemon"
        return
    fi

    run_cmd sudo mkdir -p /etc/docker
    run_cmd sudo cp "$saved_daemon" /etc/docker/daemon.json
    run_cmd sudo systemctl restart docker
}

# ---------------------------------------------------------------------------
# Bootstrap apt (Pop!_OS, Ubuntu, Mint, Zorin)
# ---------------------------------------------------------------------------

assert_supported_os_apt() {
    [[ ! -r /etc/os-release ]] && { echo "AVISO: nao foi possivel validar a distro atual."; return; }

    # shellcheck source=/dev/null
    source /etc/os-release
    echo "Distro detectada: ${PRETTY_NAME:-desconhecida}"

    if [[ "${ID:-}" != "pop" && "${ID:-}" != "ubuntu" && "${ID_LIKE:-}" != *ubuntu* ]]; then
        echo "AVISO: este bootstrap foi pensado para Pop!_OS e distros baseadas em Ubuntu."
        confirm_or_exit "Continuar mesmo assim?"
    fi
}

install_apt_packages_filtered() {
    local label="$1"
    shift
    local packages=("$@")
    local available=() unavailable=() package_name

    [[ "${#packages[@]}" -eq 0 ]] && return

    echo "==> Instalando $label"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] sudo env DEBIAN_FRONTEND=noninteractive apt install -y'
        printf ' %q' "${packages[@]}"
        printf '\n'
        return
    fi

    for package_name in "${packages[@]}"; do
        if apt-cache show "$package_name" >/dev/null 2>&1; then
            available+=("$package_name")
        else
            unavailable+=("$package_name")
        fi
    done

    if [[ "${#unavailable[@]}" -gt 0 ]]; then
        echo "AVISO: pacotes indisponiveis em $label: ${unavailable[*]}"
        append_warning "$label: ${unavailable[*]}"
    fi

    if [[ "${#available[@]}" -eq 0 ]]; then
        echo "==> Nenhum pacote instalavel para $label"
        return
    fi

    run_cmd sudo env DEBIAN_FRONTEND=noninteractive apt install -y "${available[@]}"
}

run_mysql_script_apt() {
    local sql_file="$1"
    local defaults_file

    sudo mysql --protocol=socket <"$sql_file" >/dev/null 2>&1 && return 0

    defaults_file="$(mktemp)"
    chmod 600 "$defaults_file"
    cat >"$defaults_file" <<EOF
[client]
user=$MYSQL_ROOT_USER
password=$MYSQL_ROOT_PASSWORD
EOF
    if mysql --defaults-extra-file="$defaults_file" <"$sql_file" >/dev/null 2>&1; then
        rm -f "$defaults_file"
        return 0
    fi

    rm -f "$defaults_file"
    return 1
}

configure_mysql_root_apt() {
    echo "==> Configurando MySQL ${MYSQL_ROOT_USER}@${MYSQL_ROOT_HOST}"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] sudo systemctl enable --now mysql\n'
        printf '[dry-run] ALTER USER %q@%q IDENTIFIED BY <senha-do-config>\n' \
            "$MYSQL_ROOT_USER" "$MYSQL_ROOT_HOST"
        return
    fi

    run_cmd sudo systemctl enable --now mysql

    local sql_file
    sql_file="$(mktemp)"
    chmod 600 "$sql_file"
    cat >"$sql_file" <<EOF
ALTER USER '${MYSQL_ROOT_USER}'@'${MYSQL_ROOT_HOST}' IDENTIFIED BY '$(escape_sql_string "$MYSQL_ROOT_PASSWORD")';
FLUSH PRIVILEGES;
EOF

    if ! run_mysql_script_apt "$sql_file"; then
        rm -f "$sql_file"
        echo "Erro: nao foi possivel configurar o usuario root do MySQL." >&2
        exit 1
    fi

    rm -f "$sql_file"
}

remove_conflicting_docker_packages_apt() {
    local packages=("docker.io" "docker-doc" "docker-compose" "docker-compose-v2"
        "podman-docker" "containerd" "runc")
    local installed=() pkg

    for pkg in "${packages[@]}"; do
        if dpkg-query -W -f='${db:Status-Status}' "$pkg" 2>/dev/null | grep -qx installed; then
            installed+=("$pkg")
        fi
    done

    [[ "${#installed[@]}" -eq 0 ]] && return
    echo "==> Removendo pacotes conflitantes do Docker"
    run_cmd sudo apt remove -y "${installed[@]}"
}

setup_docker_repo_apt() {
    echo "==> Configurando repositorio oficial do Docker"

    # shellcheck source=/dev/null
    source /etc/os-release
    local arch codename repo_line
    arch="$(dpkg --print-architecture)"
    codename="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
    repo_line="deb [arch=$arch signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $codename stable"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] sudo install -m 0755 -d /etc/apt/keyrings\n'
        printf '[dry-run] sudo curl -fsSL .../docker/ubuntu/gpg -o /etc/apt/keyrings/docker.asc\n'
        printf '[dry-run] echo %q | sudo tee /etc/apt/sources.list.d/docker.list\n' "$repo_line"
        printf '[dry-run] sudo apt update\n'
        return
    fi

    run_cmd sudo install -m 0755 -d /etc/apt/keyrings
    run_cmd sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
        -o /etc/apt/keyrings/docker.asc
    run_cmd sudo chmod a+r /etc/apt/keyrings/docker.asc
    printf '%s\n' "$repo_line" | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
    run_cmd sudo apt update
}

build_apt_install_lists() {
    [[ "$DRY_RUN" -eq 1 ]] && return

    : >"$APT_INSTALLABLE_FILE"
    : >"$APT_UNAVAILABLE_FILE"

    local package_name
    while IFS= read -r package_name; do
        [[ -z "$package_name" ]] && continue
        if apt-cache show "$package_name" >/dev/null 2>&1; then
            printf '%s\n' "$package_name" >>"$APT_INSTALLABLE_FILE"
        else
            printf '%s\n' "$package_name" >>"$APT_UNAVAILABLE_FILE"
        fi
    done <"$APT_RESTORE_FILE"
}

run_apt_bootstrap() {
    require_cmd sudo
    require_cmd awk
    require_cmd apt-cache
    require_cmd dpkg

    echo "Bootstrap Pop!_OS/Ubuntu-based"
    echo "Pasta de backup: $SCRIPT_DIR"
    echo "Target home: $TARGET_HOME"
    echo

    # Inicializa relatorios
    if [[ "$DRY_RUN" -ne 1 ]]; then
        mkdir -p "$SYSTEM_DIR"
        : >"$BOOTSTRAP_UNAVAILABLE_FILE"
        : >"$APT_INSTALLABLE_FILE"
        : >"$APT_UNAVAILABLE_FILE"
    fi

    assert_supported_os_apt
    confirm_or_exit "Executar o bootstrap com os passos configurados?"

    echo "==> Atualizando indices do apt"
    run_cmd sudo apt update

    # Pacotes por stack
    if [[ "$INSTALL_WEB_DEV_APT_PACKAGES" -ne 1 ]]; then
        echo "==> Pulando pacote base de desenvolvimento"
    else
        install_apt_packages_filtered "pacotes base de desenvolvimento" "${WEB_DEV_APT_PACKAGES[@]}"
    fi

    if [[ "$INSTALL_PYTHON" -ne 1 ]]; then
        echo "==> Pulando stack Python"
    else
        install_apt_packages_filtered "stack Python" "${PYTHON_APT_PACKAGES[@]}"
    fi

    if [[ "$INSTALL_PHP" -ne 1 ]]; then
        echo "==> Pulando stack PHP"
    else
        install_apt_packages_filtered "stack PHP" "${PHP_APT_PACKAGES[@]}"
    fi

    if [[ "$INSTALL_JAVA" -ne 1 ]]; then
        echo "==> Pulando Java 17"
    else
        install_apt_packages_filtered "Java 17" "${JAVA_APT_PACKAGES[@]}"
    fi

    if [[ "$INSTALL_MYSQL" -ne 1 ]]; then
        echo "==> Pulando MySQL"
    else
        install_apt_packages_filtered "MySQL" "${MYSQL_APT_PACKAGES[@]}"
        configure_mysql_root_apt
    fi

    import_mysql_dumps

    if [[ "$INSTALL_DOCKER" -ne 1 ]]; then
        echo "==> Pulando Docker"
    else
        remove_conflicting_docker_packages_apt
        setup_docker_repo_apt
        install_apt_packages_filtered "Docker" "${DOCKER_APT_PACKAGES[@]}"
        echo "==> Ajustando servico e grupo do Docker"
        run_cmd sudo systemctl enable --now docker
        getent group docker >/dev/null 2>&1 && run_cmd sudo usermod -aG docker "$USER"
        echo "AVISO: para usar Docker sem sudo, faca logout/login ou rode 'newgrp docker'."
    fi

    restore_docker_daemon

    if [[ "${INSTALL_VIRTUALBOX:-0}" -ne 1 ]]; then
        echo "==> Pulando VirtualBox"
    else
        install_apt_packages_filtered "VirtualBox" \
            "${VIRTUALBOX_APT_PACKAGES[@]+"${VIRTUALBOX_APT_PACKAGES[@]}"}"
    fi

    # Pacotes do apt salvos no backup
    if [[ "$INSTALL_APT_PACKAGES" -ne 1 ]]; then
        echo "==> Pulando reinstalacao de pacotes do apt"
    elif [[ ! -s "$APT_RESTORE_FILE" ]]; then
        echo "==> Nenhuma lista de pacotes do apt encontrada em $APT_RESTORE_FILE"
    else
        echo "==> Reinstalando pacotes manuais do apt salvos no backup"
        if [[ "$DRY_RUN" -eq 1 ]]; then
            printf '[dry-run] sudo xargs -r -a %q apt install -y\n' "$APT_INSTALLABLE_FILE"
        else
            build_apt_install_lists
            if [[ -s "$APT_UNAVAILABLE_FILE" ]]; then
                echo "AVISO: pacotes indisponiveis. Veja: $APT_UNAVAILABLE_FILE"
                append_warning "Pacotes do backup indisponiveis: $(tr '\n' ' ' <"$APT_UNAVAILABLE_FILE")"
            fi
            if [[ -s "$APT_INSTALLABLE_FILE" ]]; then
                run_cmd sudo xargs -r -a "$APT_INSTALLABLE_FILE" apt install -y || \
                    echo "AVISO: houve falha em parte dos pacotes. Revise manualmente depois."
            fi
        fi
    fi

    install_javascript_toolchain
    install_saved_neovim
    restore_login_shell
    restore_dotfiles
    restore_projects
    restore_hosts_entries
}

# ---------------------------------------------------------------------------
# Bootstrap dnf (Fedora)
# ---------------------------------------------------------------------------

assert_supported_os_fedora() {
    [[ ! -r /etc/os-release ]] && { echo "AVISO: nao foi possivel validar a distro atual."; return; }

    # shellcheck source=/dev/null
    source /etc/os-release
    echo "Distro detectada: ${PRETTY_NAME:-desconhecida}"

    if [[ "${ID:-}" != "fedora" ]]; then
        echo "AVISO: este bootstrap foi pensado para Fedora."
        confirm_or_exit "Continuar mesmo assim?"
    fi
}

install_dnf_packages_filtered() {
    local label="$1"
    shift
    local packages=("$@")
    local available=() unavailable=() pkg

    [[ "${#packages[@]}" -eq 0 ]] && return

    echo "==> Instalando $label"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] sudo dnf install -y'
        printf ' %q' "${packages[@]}"
        printf '\n'
        return
    fi

    for pkg in "${packages[@]}"; do
        if dnf repoquery --quiet "$pkg" 2>/dev/null | grep -q .; then
            available+=("$pkg")
        else
            unavailable+=("$pkg")
        fi
    done

    if [[ "${#unavailable[@]}" -gt 0 ]]; then
        echo "AVISO: pacotes indisponiveis em $label: ${unavailable[*]}"
        append_warning "$label: ${unavailable[*]}"
    fi

    if [[ "${#available[@]}" -eq 0 ]]; then
        echo "==> Nenhum pacote instalavel para $label"
        return
    fi

    run_cmd sudo dnf install -y "${available[@]}"
}

install_composer_fedora() {
    if command -v composer >/dev/null 2>&1; then
        echo "==> Composer ja instalado: $(composer --version 2>/dev/null | head -1)"
        return
    fi

    echo "==> Instalando Composer (via instalador oficial)"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] curl -sS https://getcomposer.org/installer | php -- --install-dir=/usr/local/bin --filename=composer\n'
        return
    fi

    curl -sS https://getcomposer.org/installer | \
        php -- --install-dir=/usr/local/bin --filename=composer
}

setup_mysql_repo_fedora() {
    local fedora_version
    fedora_version="$(rpm -E %fedora)"

    echo "==> Configurando repositorio MySQL Community para Fedora $fedora_version"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] sudo dnf install -y https://dev.mysql.com/get/mysql80-community-release-fc%s-1.noarch.rpm\n' \
            "$fedora_version"
        return
    fi

    if sudo dnf install -y \
        "https://dev.mysql.com/get/mysql80-community-release-fc${fedora_version}-1.noarch.rpm" \
        2>/dev/null; then
        sudo dnf config-manager --enable mysql80-community 2>/dev/null || true
    else
        echo "AVISO: repositorio MySQL indisponivel para Fedora $fedora_version."
        echo "       Verifique https://dev.mysql.com/downloads/repo/yum/ e ajuste bootstrap-fedora.conf."
        append_warning "Repositorio MySQL indisponivel para Fedora $fedora_version"
    fi
}

configure_mysql_root_fedora() {
    echo "==> Configurando MySQL ${MYSQL_ROOT_USER}@${MYSQL_ROOT_HOST}"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] sudo systemctl enable --now mysqld\n'
        printf '[dry-run] ALTER USER %q@%q IDENTIFIED BY <senha-do-config>\n' \
            "$MYSQL_ROOT_USER" "$MYSQL_ROOT_HOST"
        return
    fi

    run_cmd sudo systemctl enable --now mysqld

    local sql_file
    sql_file="$(mktemp)"
    chmod 600 "$sql_file"
    cat >"$sql_file" <<EOF
ALTER USER '${MYSQL_ROOT_USER}'@'${MYSQL_ROOT_HOST}' IDENTIFIED BY '$(escape_sql_string "$MYSQL_ROOT_PASSWORD")';
FLUSH PRIVILEGES;
EOF

    # Tenta autenticacao via socket (sem senha)
    if sudo mysql --protocol=socket <"$sql_file" >/dev/null 2>&1; then
        rm -f "$sql_file"; return
    fi

    # MySQL Community gera senha temporaria no log na primeira inicializacao
    local temp_pass
    temp_pass="$(sudo grep 'temporary password' /var/log/mysqld.log 2>/dev/null | tail -1 | awk '{print $NF}' || echo "")"
    if [[ -n "$temp_pass" ]]; then
        if mysql --connect-expired-password -u root -p"$temp_pass" <"$sql_file" >/dev/null 2>&1; then
            rm -f "$sql_file"; return
        fi
    fi

    # Tenta com a senha ja configurada (re-run do bootstrap)
    local defaults_file
    defaults_file="$(mktemp)"
    chmod 600 "$defaults_file"
    cat >"$defaults_file" <<EOF
[client]
user=$MYSQL_ROOT_USER
password=$MYSQL_ROOT_PASSWORD
EOF
    if mysql --defaults-extra-file="$defaults_file" <"$sql_file" >/dev/null 2>&1; then
        rm -f "$defaults_file" "$sql_file"; return
    fi

    rm -f "$defaults_file" "$sql_file"
    echo "Erro: nao foi possivel configurar o usuario root do MySQL." >&2
    exit 1
}

remove_conflicting_docker_packages_fedora() {
    local packages=("docker" "docker-client" "docker-client-latest" "docker-common"
        "docker-latest" "docker-latest-logrotate" "docker-logrotate"
        "docker-engine-selinux" "docker-engine")
    local installed=() pkg

    for pkg in "${packages[@]}"; do
        rpm -q "$pkg" >/dev/null 2>&1 && installed+=("$pkg")
    done

    [[ "${#installed[@]}" -eq 0 ]] && return
    echo "==> Removendo pacotes conflitantes do Docker"
    run_cmd sudo dnf remove -y "${installed[@]}"
}

run_fedora_bootstrap() {
    require_cmd sudo
    require_cmd awk
    require_cmd dnf
    require_cmd rpm

    echo "Bootstrap Fedora"
    echo "Pasta de backup: $SCRIPT_DIR"
    echo "Target home: $TARGET_HOME"
    echo

    # Inicializa relatorios
    if [[ "$DRY_RUN" -ne 1 ]]; then
        mkdir -p "$SYSTEM_DIR"
        : >"$BOOTSTRAP_UNAVAILABLE_FILE"
    fi

    assert_supported_os_fedora
    confirm_or_exit "Executar o bootstrap com os passos configurados?"

    echo "==> Atualizando indices do dnf"
    run_cmd sudo dnf makecache

    if [[ "$INSTALL_WEB_DEV_DNF_PACKAGES" -ne 1 ]]; then
        echo "==> Pulando pacotes base de desenvolvimento"
    else
        install_dnf_packages_filtered "pacotes base de desenvolvimento" "${WEB_DEV_DNF_PACKAGES[@]}"
    fi

    if [[ "$INSTALL_PYTHON" -ne 1 ]]; then
        echo "==> Pulando stack Python"
    else
        install_dnf_packages_filtered "stack Python" "${PYTHON_DNF_PACKAGES[@]}"
    fi

    if [[ "$INSTALL_PHP" -ne 1 ]]; then
        echo "==> Pulando stack PHP"
    else
        install_dnf_packages_filtered "stack PHP" "${PHP_DNF_PACKAGES[@]}"
        install_composer_fedora
    fi

    if [[ "$INSTALL_JAVA" -ne 1 ]]; then
        echo "==> Pulando Java 17"
    else
        install_dnf_packages_filtered "Java 17" "${JAVA_DNF_PACKAGES[@]}"
    fi

    if [[ "$INSTALL_MYSQL" -ne 1 ]]; then
        echo "==> Pulando MySQL"
    else
        setup_mysql_repo_fedora
        install_dnf_packages_filtered "MySQL" "${MYSQL_DNF_PACKAGES[@]}"
        configure_mysql_root_fedora
    fi

    import_mysql_dumps

    if [[ "$INSTALL_DOCKER" -ne 1 ]]; then
        echo "==> Pulando Docker"
    else
        remove_conflicting_docker_packages_fedora
        echo "==> Configurando repositorio oficial do Docker"
        if [[ "$DRY_RUN" -eq 1 ]]; then
            printf '[dry-run] sudo dnf config-manager --add-repo https://download.docker.com/linux/fedora/docker-ce.repo\n'
        else
            run_cmd sudo dnf config-manager --add-repo \
                https://download.docker.com/linux/fedora/docker-ce.repo
        fi
        install_dnf_packages_filtered "Docker" "${DOCKER_DNF_PACKAGES[@]}"
        echo "==> Ajustando servico e grupo do Docker"
        run_cmd sudo systemctl enable --now docker
        getent group docker >/dev/null 2>&1 && run_cmd sudo usermod -aG docker "$USER"
        echo "AVISO: para usar Docker sem sudo, faca logout/login ou rode 'newgrp docker'."
    fi

    restore_docker_daemon

    if [[ "${INSTALL_VIRTUALBOX:-0}" -ne 1 ]]; then
        echo "==> Pulando VirtualBox"
    else
        install_dnf_packages_filtered "VirtualBox" \
            "${VIRTUALBOX_DNF_PACKAGES[@]+"${VIRTUALBOX_DNF_PACKAGES[@]}"}"
    fi

    install_javascript_toolchain
    install_saved_neovim
    restore_login_shell
    restore_dotfiles
    restore_projects
    restore_hosts_entries
}

# ---------------------------------------------------------------------------
# Leitura de argumentos e ponto de entrada
# ---------------------------------------------------------------------------

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --yes)                AUTO_CONFIRM=1 ;;
            --dry-run)            DRY_RUN=1 ;;
            --skip-apt)           INSTALL_APT_PACKAGES=0 ;;
            --skip-neovim)        INSTALL_NEOVIM=0 ;;
            --skip-dotfiles)      RESTORE_DOTFILES=0 ;;
            --skip-projects)      RESTORE_PROJECTS=0 ;;
            --skip-dev-packages)
                INSTALL_WEB_DEV_APT_PACKAGES=0
                INSTALL_WEB_DEV_DNF_PACKAGES=0
                ;;
            --skip-python)        INSTALL_PYTHON=0 ;;
            --skip-php)           INSTALL_PHP=0 ;;
            --skip-java)          INSTALL_JAVA=0 ;;
            --skip-mysql)         INSTALL_MYSQL=0 ;;
            --skip-docker)        INSTALL_DOCKER=0 ;;
            --skip-javascript)    INSTALL_JAVASCRIPT_TOOLCHAIN=0 ;;
            --skip-virtualbox)    INSTALL_VIRTUALBOX=0 ;;
            --target-home)
                shift
                if [[ $# -eq 0 ]]; then
                    echo "Erro: --target-home precisa de um caminho." >&2
                    exit 1
                fi
                TARGET_HOME="$1"
                ;;
            --help)
                usage
                exit 0
                ;;
            *)
                echo "Opcao invalida: $1" >&2
                usage >&2
                exit 1
                ;;
        esac
        shift
    done
}

main() {
    parse_args "$@"

    [[ "$DRY_RUN" -eq 1 ]] && AUTO_CONFIRM=1

    local choice
    choice="$(choose_distro)"

    case "$choice" in
        1|2|3|4)
            [[ -f "$SCRIPT_DIR/bootstrap-popos.conf" ]] && source "$SCRIPT_DIR/bootstrap-popos.conf"
            run_apt_bootstrap
            ;;
        5)
            BOOTSTRAP_UNAVAILABLE_FILE="$SYSTEM_DIR/bootstrap-fedora-unavailable.txt"
            [[ -f "$SCRIPT_DIR/bootstrap-fedora.conf" ]] && source "$SCRIPT_DIR/bootstrap-fedora.conf"
            run_fedora_bootstrap
            ;;
        0)
            printf '  Bootstrap cancelado.\n\n'
            exit 0
            ;;
    esac

    echo
    echo "Bootstrap concluido."
}

main "$@"
