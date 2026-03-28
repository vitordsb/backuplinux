#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="$SCRIPT_DIR/backup.conf"
BACKUP_DATA_DIR="$SCRIPT_DIR/backup-data"
BACKUP_HOME_DIR="$BACKUP_DATA_DIR/home"
SYSTEM_DIR="$BACKUP_DATA_DIR/system"
PROJECTS_DIR="$BACKUP_DATA_DIR/projects"
PRIVATE_DIR="$BACKUP_DATA_DIR/private"
MYSQL_DIR="$BACKUP_DATA_DIR/mysql"
PROJECT_ENV_DIR="$PRIVATE_DIR/project-secrets"
PROJECT_ENV_ROOTS_FILE="$PROJECT_ENV_DIR/roots.tsv"
ROOTS_FILE="$PROJECTS_DIR/roots.tsv"
BACKUP_HOME_FILE="$PROJECTS_DIR/backup-home.txt"
SCRIPT_PARENT_DIR="$(dirname "$SCRIPT_DIR")"

DOTFILES=(
    ".profile"
    ".gitconfig"
    ".config/nvim"
    ".config/fish"
    ".local/share/fonts"
    ".config/neofetch"
)

HOME_PATHS=()
HOME_PATH_EXCLUDES=()

PROJECT_ROOTS=(
    "$HOME/Desktop/Startup/services"
)

SENSITIVE_PATHS=()
BACKUP_PROJECT_ENV_FILES=1
PROJECT_ENV_EXCLUDE_PATTERNS=()
CREATE_ARCHIVE_AFTER_BACKUP=1
ARCHIVE_PREFIX="$(basename "$SCRIPT_DIR")"
ARCHIVE_OUTPUT_DIR="$BACKUP_DATA_DIR/artifacts"

APT_RESTORE_EXCLUDES=()

BACKUP_SYSTEM_STATE=1
BACKUP_PROJECTS=1
CLEANUP_AFTER_ARCHIVE=0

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

sanitize_name() {
    printf '%s' "$1" | tr ' /' '--' | tr -cs '[:alnum:]._-' '-'
}

make_root_slug() {
    local root="$1"
    local base hash

    base="$(basename "$root")"
    hash="$(printf '%s' "$root" | sha1sum | awk '{print substr($1, 1, 8)}')"

    printf '%s-%s' "$(sanitize_name "$base")" "$hash"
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

sync_path() {
    local source_path="$1"
    local dest_path="$2"
    local label="$3"

    if [[ ! -e "$source_path" ]]; then
        echo "AVISO: $label nao encontrado. Pulando."
        return
    fi

    mkdir -p "$(dirname "$dest_path")"

    if [[ -d "$source_path" && ! -L "$source_path" ]]; then
        mkdir -p "$dest_path"
        rsync -a --delete "$source_path/" "$dest_path/"
    else
        rsync -a "$source_path" "$dest_path"
    fi

    echo "Salvo: $label"
}

backup_dotfiles() {
    local rel_path

    echo "==> Backup dos dotfiles"
    for rel_path in "${DOTFILES[@]}"; do
        sync_path "$HOME/$rel_path" "$BACKUP_HOME_DIR/$rel_path" "$rel_path"
    done
}

backup_home_paths() {
    local rel_path source_path dest_path

    if [[ "${#HOME_PATHS[@]}" -eq 0 ]]; then
        return
    fi

    echo "==> Backup dos caminhos extras do usuario"

    local base_rsync_args=(-a --delete)
    for excl in "${HOME_PATH_EXCLUDES[@]+"${HOME_PATH_EXCLUDES[@]}"}"; do
        base_rsync_args+=(--exclude="$excl")
    done

    for rel_path in "${HOME_PATHS[@]}"; do
        source_path="$HOME/$rel_path"
        dest_path="$BACKUP_HOME_DIR/$rel_path"

        if [[ ! -e "$source_path" ]]; then
            echo "AVISO: $rel_path nao encontrado. Pulando."
            continue
        fi

        if [[ -d "$source_path" && ! -L "$source_path" ]]; then
            local rsync_args=("${base_rsync_args[@]}")
            append_nested_path_exclude "$source_path" "$SCRIPT_DIR" rsync_args

            mkdir -p "$dest_path"
            rsync "${rsync_args[@]}" "$source_path/" "$dest_path/"
        else
            rsync -a "$source_path" "$dest_path"
        fi

        echo "Salvo: $rel_path"
    done
}

backup_sensitive_paths() {
    local rel_path

    rm -rf "$PRIVATE_DIR"

    if [[ "${#SENSITIVE_PATHS[@]}" -eq 0 ]]; then
        return
    fi

    echo "==> Backup dos itens sensiveis"

    for rel_path in "${SENSITIVE_PATHS[@]}"; do
        sync_path "$HOME/$rel_path" "$PRIVATE_DIR/$rel_path" "$rel_path"
    done
}

write_optional_command_output() {
    local output_file="$1"
    shift

    if "$@" >"$output_file" 2>/dev/null; then
        return
    fi

    rm -f "$output_file"
}

write_neovim_state() {
    local version_file="$SYSTEM_DIR/neovim-version.txt"
    local binary_file="$SYSTEM_DIR/neovim-bin.txt"

    if ! command -v nvim >/dev/null 2>&1; then
        rm -f "$version_file" "$binary_file"
        return
    fi

    nvim --version | head -n 1 >"$version_file"
    command -v nvim >"$binary_file"
}

write_login_shell_state() {
    local shell_file="$SYSTEM_DIR/login-shell.txt"
    local current_shell

    current_shell="$(getent passwd "$USER" | cut -d: -f7 || true)"
    if [[ -z "$current_shell" ]]; then
        rm -f "$shell_file"
        return
    fi

    printf '%s\n' "$current_shell" >"$shell_file"
}

write_apt_restore_list() {
    local manual_file="$SYSTEM_DIR/apt-manual.txt"
    local restore_file="$SYSTEM_DIR/apt-manual-restore.txt"
    local filter_file

    [[ -f "$manual_file" ]] || return

    if [[ "${#APT_RESTORE_EXCLUDES[@]}" -eq 0 ]]; then
        cp "$manual_file" "$restore_file"
        return
    fi

    filter_file="$(mktemp)"
    printf '%s\n' "${APT_RESTORE_EXCLUDES[@]}" >"$filter_file"
    grep -vxFf "$filter_file" "$manual_file" >"$restore_file" || true
    rm -f "$filter_file"
}

backup_system_state() {
    echo "==> Exportando estado do sistema"

    rm -rf "$SYSTEM_DIR"
    mkdir -p "$SYSTEM_DIR"

    printf '%s\n' "$HOME" >"$SYSTEM_DIR/home-path.txt"
    date --iso-8601=seconds >"$SYSTEM_DIR/generated-at.txt"

    if [[ -r /etc/os-release ]]; then
        cp /etc/os-release "$SYSTEM_DIR/os-release"
    fi

    if command -v apt-mark >/dev/null 2>&1; then
        apt-mark showmanual | sort >"$SYSTEM_DIR/apt-manual.txt"
        write_apt_restore_list
    fi

    if command -v dpkg-query >/dev/null 2>&1; then
        dpkg-query -W -f='${binary:Package}\t${Version}\n' | sort >"$SYSTEM_DIR/dpkg-packages.tsv"
    fi

    if command -v snap >/dev/null 2>&1; then
        snap list >"$SYSTEM_DIR/snap-list.txt"
    fi

    if command -v flatpak >/dev/null 2>&1; then
        flatpak list --app --columns=application,branch,origin >"$SYSTEM_DIR/flatpak-apps.txt"
    fi

    write_optional_command_output "$SYSTEM_DIR/git-global-config.txt" git config --global --list
    write_optional_command_output "$SYSTEM_DIR/crontab.txt" crontab -l
    write_neovim_state
    write_login_shell_state

    if [[ -f "$HOME/.nvm/alias/default" ]]; then
        cp "$HOME/.nvm/alias/default" "$SYSTEM_DIR/nvm-default.txt"
    fi

    write_optional_command_output "$SYSTEM_DIR/npm-global.txt" npm list -g --depth=0
    write_optional_command_output "$SYSTEM_DIR/pip-user.txt" pip3 list --user
    write_optional_command_output "$SYSTEM_DIR/composer-global.txt" composer global show --no-ansi

    if [[ -r /etc/hosts ]]; then
        cp /etc/hosts "$SYSTEM_DIR/hosts"
    fi

    if [[ -r /etc/docker/daemon.json ]]; then
        cp /etc/docker/daemon.json "$SYSTEM_DIR/docker-daemon.json"
    fi
}

discover_git_repos() {
    local root="$1"

    find "$root" \
        \( -type d \( -name node_modules -o -name dist -o -name build -o -name coverage -o -name .next -o -name vendor \) -prune \) -o \
        \( \( -type d -o -type f \) -name .git -print0 \)
}

discover_project_env_files() {
    local root="$1"

    find "$root" \
        \( -type d \( -name .git -o -name node_modules -o -name dist -o -name build -o -name coverage -o -name .next -o -name vendor \) -prune \) -o \
        \( -type f \( -name '.env' -o -name '.env.*' \) -print0 \)
}

should_skip_project_env_file() {
    local file_path="$1"
    local base_name
    local pattern

    base_name="$(basename "$file_path")"

    for pattern in "${PROJECT_ENV_EXCLUDE_PATTERNS[@]}"; do
        [[ -z "$pattern" ]] && continue
        case "$base_name" in
            $pattern)
                return 0
                ;;
        esac
    done

    return 1
}

backup_project_env_files() {
    local root root_slug env_file rel_path dest_path found_any

    if [[ "$BACKUP_PROJECT_ENV_FILES" -ne 1 ]]; then
        return
    fi

    echo "==> Backup dos .env dos projetos"
    rm -rf "$PROJECT_ENV_DIR"
    mkdir -p "$PROJECT_ENV_DIR"
    : >"$PROJECT_ENV_ROOTS_FILE"

    for root in "${PROJECT_ROOTS[@]}"; do
        if [[ ! -d "$root" ]]; then
            echo "AVISO: raiz de projetos nao encontrada para .env: $root"
            continue
        fi

        root_slug="$(make_root_slug "$root")"
        printf '%s\t%s\n' "$root_slug" "$root" >>"$PROJECT_ENV_ROOTS_FILE"
        found_any=0

        while IFS= read -r -d '' env_file; do
            if should_skip_project_env_file "$env_file"; then
                continue
            fi

            rel_path="${env_file#"$root/"}"
            dest_path="$PROJECT_ENV_DIR/$root_slug/$rel_path"
            mkdir -p "$(dirname "$dest_path")"
            rsync -a "$env_file" "$dest_path"
            chmod 600 "$dest_path"
            echo "Salvo env: $rel_path"
            found_any=1
        done < <(discover_project_env_files "$root" | sort -z)

        if [[ "$found_any" -eq 0 ]]; then
            echo "AVISO: nenhum .env relevante encontrado em $root"
        fi
    done
}

save_remotes() {
    local repo_path="$1"
    local output_file="$2"
    local remote fetch_url push_url

    : >"$output_file"

    while IFS= read -r remote; do
        [[ -z "$remote" ]] && continue
        fetch_url="$(git -C "$repo_path" remote get-url "$remote")"
        push_url="$(git -C "$repo_path" remote get-url --push "$remote" 2>/dev/null || printf '%s' "$fetch_url")"
        printf '%s\t%s\t%s\n' "$remote" "$fetch_url" "$push_url" >>"$output_file"
    done < <(git -C "$repo_path" remote)
}

save_untracked_files() {
    local repo_path="$1"
    local archive_path="$2"
    local list_file

    list_file="$(mktemp)"
    git -C "$repo_path" ls-files --others --exclude-standard -z >"$list_file"

    if [[ -s "$list_file" ]]; then
        tar -C "$repo_path" --null -T "$list_file" -czf "$archive_path"
    else
        rm -f "$archive_path"
    fi

    rm -f "$list_file"
}

backup_git_repo() {
    local root="$1"
    local root_slug="$2"
    local repo_path="$3"
    local rel_path backup_dir

    if [[ "$repo_path" == "$root" ]]; then
        rel_path="__root__"
    else
        rel_path="${repo_path#"$root/"}"
    fi

    backup_dir="$PROJECTS_DIR/$root_slug/$rel_path"
    mkdir -p "$backup_dir"

    printf '%s\n' "$repo_path" >"$backup_dir/repo-path.txt"
    git -C "$repo_path" status --short --branch >"$backup_dir/status.txt" || true
    git -C "$repo_path" stash list >"$backup_dir/stash-list.txt" || true
    git -C "$repo_path" submodule status --recursive >"$backup_dir/submodules.txt" 2>/dev/null || : >"$backup_dir/submodules.txt"
    git -C "$repo_path" for-each-ref refs/heads --format='%(refname:short)\t%(upstream:short)' >"$backup_dir/branch-upstreams.tsv"
    git -C "$repo_path" symbolic-ref -q --short HEAD >"$backup_dir/head-ref.txt" || : >"$backup_dir/head-ref.txt"
    git -C "$repo_path" diff >"$backup_dir/unstaged.patch" || true
    git -C "$repo_path" diff --cached >"$backup_dir/staged.patch" || true
    save_remotes "$repo_path" "$backup_dir/remotes.tsv"
    save_untracked_files "$repo_path" "$backup_dir/untracked-files.tar.gz"

    if git -C "$repo_path" rev-parse --verify HEAD >/dev/null 2>&1; then
        git -C "$repo_path" rev-parse HEAD >"$backup_dir/head-commit.txt"
        git -C "$repo_path" bundle create "$backup_dir/repo.bundle" --all >/dev/null
    else
        : >"$backup_dir/head-commit.txt"
        tar -C "$repo_path" --exclude=.git -czf "$backup_dir/working-tree.tar.gz" .
    fi

    echo "Snapshot Git salvo: $repo_path"
}

backup_projects() {
    local root root_slug git_entry repo_path found_any

    echo "==> Gerando snapshots Git dos projetos"

    rm -rf "$PROJECTS_DIR"
    mkdir -p "$PROJECTS_DIR"
    printf '%s\n' "$HOME" >"$BACKUP_HOME_FILE"
    : >"$ROOTS_FILE"

    for root in "${PROJECT_ROOTS[@]}"; do
        if [[ ! -d "$root" ]]; then
            echo "AVISO: raiz de projetos nao encontrada: $root"
            continue
        fi

        root_slug="$(make_root_slug "$root")"
        printf '%s\t%s\n' "$root_slug" "$root" >>"$ROOTS_FILE"

        found_any=0
        while IFS= read -r -d '' git_entry; do
            repo_path="${git_entry%/.git}"
            backup_git_repo "$root" "$root_slug" "$repo_path"
            found_any=1
        done < <(discover_git_repos "$root" | sort -z)

        if [[ "$found_any" -eq 0 ]]; then
            echo "AVISO: nenhum repositorio Git encontrado em $root"
        fi
    done
}

backup_mysql_databases() {
    if [[ "${BACKUP_MYSQL:-0}" -ne 1 ]]; then
        return
    fi

    if ! command -v mysqldump >/dev/null 2>&1; then
        echo "AVISO: mysqldump nao encontrado. Pulando backup MySQL."
        return
    fi

    local db_list
    local mysql_args=()

    [[ -n "${MYSQL_USER:-}" ]] && mysql_args+=(-u "$MYSQL_USER")
    [[ -n "${MYSQL_PASSWORD:-}" ]] && mysql_args+=(-p"$MYSQL_PASSWORD")

    echo "==> Backup dos bancos MySQL"

    db_list=$(mysql "${mysql_args[@]}" --skip-column-names -e \
        "SELECT schema_name FROM information_schema.schemata
         WHERE schema_name NOT IN ('information_schema','performance_schema','mysql','sys');" \
        2>/dev/null || true)

    if [[ -z "$db_list" ]]; then
        echo "AVISO: nenhum banco encontrado ou sem acesso ao MySQL"
        return
    fi

    rm -rf "$MYSQL_DIR"
    mkdir -p "$MYSQL_DIR"

    while IFS= read -r db; do
        [[ -z "$db" ]] && continue
        echo "Exportando banco: $db"
        mysqldump "${mysql_args[@]}" --single-transaction --routines --triggers "$db" \
            > "$MYSQL_DIR/${db}.sql"
    done <<< "$db_list"

    echo "Dumps MySQL salvos em: $MYSQL_DIR/"
}

write_restore_instructions() {
    local archive_path="$1"
    local checksum_path="$2"
    local instructions_path="$3"
    local archive_name checksum_name extracted_dir

    archive_name="$(basename "$archive_path")"
    checksum_name="$(basename "$checksum_path")"
    extracted_dir="$(basename "$SCRIPT_DIR")"

    cat >"$instructions_path" <<EOF
Backup gerado em: $(date --iso-8601=seconds)

Arquivos:
- $archive_name
- $checksum_name

Na maquina nova:

1. Copie os dois arquivos para a nova maquina.
2. Entre na pasta onde eles estao.
3. Valide a integridade:
   sha256sum -c "$checksum_name"
4. Extraia o backup:
   tar -xf "$archive_name"
5. Entre na pasta extraida:
   cd "$extracted_dir"
6. Rode o bootstrap:
   ./bootstrap.sh

O arquivo bootstrap.sh ja vai dentro do pacote final.

Se quiser revisar sem executar instalacoes:
   ./bootstrap.sh --dry-run

Se quiser restaurar os projetos para outro home:
   TARGET_HOME=/home/novo-usuario ./bootstrap.sh --yes

AVISO:
- Este backup contem segredos como .ssh, .env e senha do MySQL em texto puro.
- Guarde os arquivos em local privado ou criptografado.
EOF
}

package_backup_archive() {
    local archive_base archive_path checksum_path instructions_path resolved_output_dir exclude_path

    if [[ "$CREATE_ARCHIVE_AFTER_BACKUP" -ne 1 ]]; then
        return
    fi

    mkdir -p "$ARCHIVE_OUTPUT_DIR"
    resolved_output_dir="$(cd "$ARCHIVE_OUTPUT_DIR" && pwd -P)"

    if [[ "$resolved_output_dir" == "$SCRIPT_DIR" ]]; then
        echo "Erro: ARCHIVE_OUTPUT_DIR nao pode ser a raiz de $SCRIPT_DIR. Use uma subpasta, como backup-data/artifacts/." >&2
        exit 1
    fi

    archive_base="$ARCHIVE_OUTPUT_DIR/$ARCHIVE_PREFIX-$(date +%Y-%m-%d-%H%M%S)"
    archive_path="${archive_base}.tar.xz"
    checksum_path="${archive_base}.tar.xz.sha256"
    instructions_path="${archive_base}.restore.txt"

    echo "==> Empacotando backup em arquivo unico (tar.xz — pode demorar alguns minutos)"
    exclude_path=""
    if [[ "$resolved_output_dir" == "$SCRIPT_DIR/"* ]]; then
        exclude_path="$(basename "$SCRIPT_DIR")/${resolved_output_dir#"$SCRIPT_DIR"/}"
    fi

    if [[ -n "$exclude_path" ]]; then
        XZ_OPT="-T0" tar -C "$SCRIPT_PARENT_DIR" --exclude="$exclude_path" -cJf "$archive_path" "$(basename "$SCRIPT_DIR")"
    else
        XZ_OPT="-T0" tar -C "$SCRIPT_PARENT_DIR" -cJf "$archive_path" "$(basename "$SCRIPT_DIR")"
    fi

    sha256sum "$archive_path" >"$checksum_path"
    write_restore_instructions "$archive_path" "$checksum_path" "$instructions_path"

    echo "Arquivo gerado: $archive_path"
    echo "Checksum gerado: $checksum_path"
    echo "Instrucoes geradas: $instructions_path"
}

cleanup_backup_data() {
    if [[ "${CLEANUP_AFTER_ARCHIVE:-0}" -ne 1 ]]; then
        return
    fi

    echo "==> Limpando dados locais do backup (arquivo final ja gerado)"

    local -a to_remove=()

    to_remove+=("$BACKUP_HOME_DIR" "$SYSTEM_DIR" "$PROJECTS_DIR" "$PRIVATE_DIR" "$MYSQL_DIR")

    local path
    for path in "${to_remove[@]}"; do
        [[ -e "$path" ]] || continue
        rm -rf "$path"
        echo "  Removido: ${path#"$BACKUP_DATA_DIR/"}"
    done

    echo
    echo "Pronto para enviar ao Drive:"
    ls -lh "$ARCHIVE_OUTPUT_DIR"/*.tar.xz 2>/dev/null || true
}

main() {
    require_cmd rsync
    require_cmd git
    require_cmd sha1sum
    require_cmd tar
    require_cmd sha256sum

    echo "Salvando backup em: $SCRIPT_DIR"
    echo

    backup_dotfiles
    backup_home_paths
    backup_sensitive_paths
    backup_project_env_files
    backup_mysql_databases

    if [[ "$BACKUP_SYSTEM_STATE" -eq 1 ]]; then
        backup_system_state
    fi

    if [[ "$BACKUP_PROJECTS" -eq 1 ]]; then
        backup_projects
    fi

    package_backup_archive
    cleanup_backup_data

    echo
    echo "Backup concluido."
}

main "$@"
