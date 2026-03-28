#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKUP_DATA_DIR="$SCRIPT_DIR/backup-data"
PROJECTS_DIR="$BACKUP_DATA_DIR/projects"
PRIVATE_DIR="$BACKUP_DATA_DIR/private"
PROJECT_ENV_DIR="$PRIVATE_DIR/project-secrets"
PROJECT_ENV_ROOTS_FILE="$PROJECT_ENV_DIR/roots.tsv"
ROOTS_FILE="$PROJECTS_DIR/roots.tsv"
BACKUP_HOME_FILE="$PROJECTS_DIR/backup-home.txt"
TARGET_HOME="${TARGET_HOME:-$HOME}"
AUTO_CONFIRM="${AUTO_CONFIRM:-0}"

require_cmd() {
    if ! command -v "$1" >/dev/null 2>&1; then
        echo "Erro: comando obrigatorio nao encontrado: $1" >&2
        exit 1
    fi
}

path_has_files() {
    local path="$1"

    [[ -d "$path" ]] || return 1
    [[ -n "$(find "$path" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]]
}

restore_remotes() {
    local backup_dir="$1"
    local repo_path="$2"
    local remote fetch_url push_url

    [[ -f "$backup_dir/remotes.tsv" ]] || return

    while IFS=$'\t' read -r remote fetch_url push_url; do
        [[ -z "$remote" ]] && continue

        if git -C "$repo_path" remote get-url "$remote" >/dev/null 2>&1; then
            git -C "$repo_path" remote set-url "$remote" "$fetch_url"
        else
            git -C "$repo_path" remote add "$remote" "$fetch_url"
        fi

        if [[ -n "$push_url" ]]; then
            git -C "$repo_path" remote set-url --push "$remote" "$push_url"
        fi
    done <"$backup_dir/remotes.tsv"
}

restore_branch_upstreams() {
    local backup_dir="$1"
    local repo_path="$2"
    local branch upstream

    [[ -f "$backup_dir/branch-upstreams.tsv" ]] || return

    while IFS=$'\t' read -r branch upstream; do
        [[ -z "$branch" || -z "$upstream" ]] && continue
        git -C "$repo_path" branch --set-upstream-to "$upstream" "$branch" >/dev/null 2>&1 || true
    done <"$backup_dir/branch-upstreams.tsv"
}

apply_saved_changes() {
    local backup_dir="$1"
    local repo_path="$2"

    if [[ -s "$backup_dir/staged.patch" ]]; then
        git -C "$repo_path" apply --index "$backup_dir/staged.patch" || {
            echo "AVISO: nao foi possivel reaplicar staged.patch em $repo_path"
        }
    fi

    if [[ -s "$backup_dir/unstaged.patch" ]]; then
        git -C "$repo_path" apply "$backup_dir/unstaged.patch" || {
            echo "AVISO: nao foi possivel reaplicar unstaged.patch em $repo_path"
        }
    fi

    if [[ -f "$backup_dir/untracked-files.tar.gz" ]]; then
        tar -xzf "$backup_dir/untracked-files.tar.gz" -C "$repo_path"
    fi
}

restore_bundle_repo() {
    local backup_dir="$1"
    local repo_path="$2"
    local head_ref head_commit stash_commit

    mkdir -p "$repo_path"
    git init "$repo_path" >/dev/null
    git -C "$repo_path" symbolic-ref HEAD refs/heads/__restore__ >/dev/null
    git -C "$repo_path" fetch "$backup_dir/repo.bundle" 'refs/*:refs/*' >/dev/null

    if git -C "$repo_path" rev-parse --verify refs/stash >/dev/null 2>&1; then
        stash_commit="$(git -C "$repo_path" rev-parse refs/stash)"
        git -C "$repo_path" update-ref -d refs/stash >/dev/null 2>&1 || true
        git -C "$repo_path" stash store -m "Restored stash" "$stash_commit" >/dev/null
    fi

    restore_remotes "$backup_dir" "$repo_path"
    restore_branch_upstreams "$backup_dir" "$repo_path"

    if [[ -s "$backup_dir/head-ref.txt" ]]; then
        head_ref="$(<"$backup_dir/head-ref.txt")"
        git -C "$repo_path" checkout "$head_ref" >/dev/null 2>&1 || true
    elif [[ -s "$backup_dir/head-commit.txt" ]]; then
        head_commit="$(<"$backup_dir/head-commit.txt")"
        git -C "$repo_path" checkout --detach "$head_commit" >/dev/null 2>&1 || true
    fi

    apply_saved_changes "$backup_dir" "$repo_path"
}

restore_working_tree_repo() {
    local backup_dir="$1"
    local repo_path="$2"

    mkdir -p "$repo_path"
    tar -xzf "$backup_dir/working-tree.tar.gz" -C "$repo_path"
    git -C "$repo_path" init >/dev/null 2>&1 || true
    restore_remotes "$backup_dir" "$repo_path"
}

resolve_target_root() {
    local original_root="$1"
    local backup_home="$2"

    if [[ -n "$backup_home" && "$original_root" == "$backup_home"* ]]; then
        printf '%s%s\n' "$TARGET_HOME" "${original_root#"$backup_home"}"
        return
    fi

    printf '%s\n' "$original_root"
}

restore_project_envs_for_root() {
    local slug="$1"
    local target_root="$2"
    local env_file rel_path dest_path

    [[ -d "$PROJECT_ENV_DIR/$slug" ]] || return

    while IFS= read -r -d '' env_file; do
        rel_path="${env_file#"$PROJECT_ENV_DIR/$slug/"}"
        dest_path="$target_root/$rel_path"
        mkdir -p "$(dirname "$dest_path")"
        rsync -a "$env_file" "$dest_path"
        chmod 600 "$dest_path"
        echo "Env restaurado: $dest_path"
    done < <(find "$PROJECT_ENV_DIR/$slug" -type f -print0 | sort -z)
}

main() {
    local backup_home slug original_root target_root artifact backup_dir rel_path repo_path reply
    declare -A restored_env_roots=()

    require_cmd git
    require_cmd tar

    if [[ ! -f "$ROOTS_FILE" ]]; then
        echo "Nenhum backup de projetos encontrado em $PROJECTS_DIR"
        exit 1
    fi

    if [[ -f "$BACKUP_HOME_FILE" ]]; then
        backup_home="$(<"$BACKUP_HOME_FILE")"
    else
        backup_home=""
    fi

    echo "Restaurando projetos a partir de $PROJECTS_DIR"
    echo "Os caminhos base serao recriados abaixo de $TARGET_HOME quando fizer sentido."
    if [[ "$AUTO_CONFIRM" -ne 1 ]]; then
        read -r -p "Tem certeza? (s/n) " reply

        if [[ ! "$reply" =~ ^[Ss]$ ]]; then
            exit 1
        fi
    fi

    while IFS=$'\t' read -r slug original_root; do
        [[ -z "$slug" || -z "$original_root" ]] && continue

        target_root="$(resolve_target_root "$original_root" "$backup_home")"
        mkdir -p "$target_root"

        while IFS= read -r -d '' artifact; do
            backup_dir="$(dirname "$artifact")"
            rel_path="${backup_dir#"$PROJECTS_DIR/$slug/"}"
            repo_path="$target_root/$rel_path"

            if [[ -e "$repo_path/.git" ]] || path_has_files "$repo_path"; then
                echo "AVISO: destino ja existe e nao esta vazio, pulando: $repo_path"
                continue
            fi

            if [[ "$artifact" == *.bundle ]]; then
                restore_bundle_repo "$backup_dir" "$repo_path"
            else
                restore_working_tree_repo "$backup_dir" "$repo_path"
            fi

            echo "Projeto restaurado: $repo_path"
        done < <(find "$PROJECTS_DIR/$slug" -type f \( -name 'repo.bundle' -o -name 'working-tree.tar.gz' \) -print0 | sort -z)

        restore_project_envs_for_root "$slug" "$target_root"
        restored_env_roots["$slug"]=1
    done <"$ROOTS_FILE"

    if [[ -f "$PROJECT_ENV_ROOTS_FILE" ]]; then
        while IFS=$'\t' read -r slug original_root; do
            [[ -z "$slug" || -z "$original_root" ]] && continue
            [[ -n "${restored_env_roots[$slug]:-}" ]] && continue
            target_root="$(resolve_target_root "$original_root" "$backup_home")"
            restore_project_envs_for_root "$slug" "$target_root"
        done <"$PROJECT_ENV_ROOTS_FILE"
    fi

    echo
    echo "Restauracao dos projetos concluida."
}

main "$@"
