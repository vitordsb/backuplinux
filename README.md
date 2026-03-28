## Backup do meu Linux

Essa pasta agora cobre 3 coisas:

1. `dotfiles` e configs do dia a dia
2. inventario do sistema para reinstalar mais rapido em distros baseadas em Ubuntu
3. snapshots Git dos projetos em `~/Desktop/Startup/services`

Para a raiz nao virar bagunca, os dados gerados pelo backup ficam concentrados em `backup-data/`.

Se essa pasta nao estiver sincronizada em algum lugar seguro, o backup continua sendo so local. O ideal e manter isso num Git privado, HD externo, Syncthing, drive criptografado ou algo equivalente.

### Arquivos principais

- `backup.conf`: lista dos dotfiles, caminhos extras do usuario e das pastas de projetos que entram no backup
- `backup.sh`: atualiza os dotfiles, exporta estado do sistema e gera snapshot Git dos projetos
- `bootstrap-popos.conf`: define os pacotes/versoes do bootstrap da maquina nova
- `install.sh`: restaura apenas os dotfiles na home atual
- `install-javascript-toolchain.sh`: instala Node.js, npm, pnpm, yarn e bun no usuario atual
- `install-neovim.sh`: instala o Neovim oficial sem depender do pacote antigo do `apt`
- `bootstrap.sh`: prepara a maquina nova e chama os restores na ordem certa
- `restore-projects.sh`: recria os repositorios salvos em `backup-data/projects/`
- `backup-data/`: concentra os dados gerados do backup, como home, sistema, projetos, segredos e artefatos

### Como salvar o estado atual

Rode:

```bash
./backup.sh
```

Isso faz:

- copia os arquivos listados em `backup.conf`
- copia os caminhos listados em `HOME_PATHS`; hoje o `~/Desktop` inteiro entra no backup, sem exclusoes extras no `backup.conf`
- ignora automaticamente a propria pasta `backuplinux` quando ela estiver dentro do `Desktop`, para nao gerar recursao
- copia os itens sensiveis listados em `SENSITIVE_PATHS` para `backup-data/private/`
- copia os `.env` relevantes dos projetos para `backup-data/private/project-secrets/`
- gera `backup-data/system/apt-manual.txt`, `backup-data/system/apt-manual-restore.txt`, `backup-data/system/dpkg-packages.tsv` e outros arquivos de inventario
- cria em `backup-data/projects/` um snapshot de cada repo Git encontrado
- gera automaticamente um `.tar.xz`, um `.sha256` e um `.restore.txt` no diretório de saida configurado

Os arquivos compactados sao controlados por `CREATE_ARCHIVE_AFTER_BACKUP`, `ARCHIVE_PREFIX` e `ARCHIVE_OUTPUT_DIR` no `backup.conf`. O padrao agora e salvar tudo em `backuplinux/backup-data/artifacts/`. O pacote final ja inclui o `bootstrap.sh` e os demais scripts da pasta.

Cada projeto salvo em `backup-data/projects/` guarda:

- `repo.bundle`: historico Git completo local, incluindo branches e stash
- `stash-list.txt`: referencia rapida das entradas de stash no momento do backup
- `staged.patch` e `unstaged.patch`: mudancas nao commitadas
- `untracked-files.tar.gz`: arquivos nao rastreados
- `remotes.tsv`: URLs dos remotos

Os `.env` dos projetos ficam em `backup-data/private/project-secrets/`, separados do snapshot Git. Por padrao entram arquivos como `.env`, `.env.local`, `.env.production` e similares, mas ficam de fora nomes que casam com `*.example`, `*.sample` e `*.dist`.

### Como trocar de distro sem sofrer

Depois de instalar a nova distro baseada em Ubuntu:

1. instale pelo menos `git`, `rsync` e `tar`
2. traga esta pasta de volta para a maquina
3. instale o Neovim oficial antes de restaurar sua config:

```bash
NVIM_VERSION=$(awk '{print $2}' "./backup-data/system/neovim-version.txt") ./install-neovim.sh
```

4. rode `./install.sh` para restaurar os dotfiles e caminhos extras do usuario
5. rode `./restore-projects.sh` para recriar os projetos
6. se quiser reinstalar os pacotes manuais, use:

```bash
sudo apt update
xargs -a "./backup-data/system/apt-manual-restore.txt" sudo apt install -y
```

O arquivo `apt-manual-restore.txt` exclui `neovim` e outros pacotes que o bootstrap gerencia diretamente, como Docker, MySQL, Python base, Java 17 e a parte de Node.js fora do `apt`.

O bootstrap tambem tenta separar pacotes disponiveis e indisponiveis na distro atual. O que nao existir vai para `backup-data/system/apt-unavailable-on-target.txt`, em vez de derrubar o fluxo inteiro logo no comeco.

Se quiser fazer isso em uma tacada so, use:

```bash
./bootstrap.sh
```

Ou, para revisar sem executar:

```bash
./bootstrap.sh --dry-run
```

Flags uteis:

- `--yes`: nao pergunta confirmacao
- `--skip-projects`: nao restaura os projetos
- `--skip-apt`: nao reinstala os pacotes do apt
- `--skip-javascript`: nao instala Node.js, npm, pnpm, yarn e bun
- `--skip-mysql`: nao instala/configura MySQL
- `--skip-docker`: nao instala/configura Docker
- `--target-home /home/novo-usuario`: restaura projetos para outro home

### Stack de desenvolvimento web

O `bootstrap.sh` agora tambem consegue preparar a maquina nova com:

- MySQL server e client
- Node.js, npm, pnpm, yarn e bun
- PHP com extensoes comuns e Composer
- Java 17 JDK e JRE
- Docker Engine, Buildx e Compose plugin
- Python 3 com `pip` e `venv`
- pacote base de desenvolvimento com compiladores, libs e utilitarios comuns

Esses valores ficam em `bootstrap-popos.conf`.

Hoje, os padroes salvos sao:

- MySQL root: usuario `root`, senha `senha123`
- Node.js: `v24.13.0`
- pnpm: `10.29.3`
- yarn: `1.22.22`
- bun: `1.3.8`

AVISO: `bootstrap-popos.conf` guarda a senha do MySQL em texto puro. So mantenha esta pasta em local privado ou criptografado.

Se o usuario/home mudar na nova distro, voce pode restaurar os projetos para outro home assim:

```bash
TARGET_HOME=/home/novo-usuario ./restore-projects.sh
```

### O que isso resolve

Quando um projeto esta com commits locais, branches locais, stash ou alteracoes ainda nao enviadas, baixar de novo do Git remoto nao traz esse estado. O `backup.sh` salva esse estado local para voce nao perder a configuracao real do projeto.

O `backup.sh` tambem salva a versao atual do Neovim em `backup-data/system/neovim-version.txt`. Hoje, nesta maquina, o binario detectado e `NVIM v0.11.6`.

Agora o backup tambem cobre `~/.ssh` e `~/.local/share/keyrings` por padrao, com restauracao de permissoes adequadas quando necessario. Outros itens chatos de trocar de sistema podem ser adicionados em `SENSITIVE_PATHS` no `backup.conf`, como `.gnupg`, `.aws`, `.config/Code/User` e `.docker/config.json`.

Agora o restore dos projetos tambem recoloca os `.env` salvos no caminho original, mesmo quando o repositorio ja existe e o restore Git e pulado.

Pastas importantes fora do padrao de dotfiles podem entrar em `HOME_PATHS`. Hoje o backup ja inclui o `~/Desktop` inteiro, com protecao para nao copiar a propria pasta `backuplinux` para dentro dela mesma.

O Fish shell entra no bootstrap como pacote explicito, `~/.config/fish` ja faz parte dos dotfiles, e o shell padrao salvo no backup tambem e reaplicado na maquina nova quando estiver disponivel.

### O que ainda fica por sua conta

- segredos fora do padrao de `.env` que voce ainda nao listar manualmente no backup
- programas instalados fora do `apt`, `snap` ou `flatpak`
- bancos locais, containers e volumes Docker

Se quiser, o proximo passo natural e eu montar tambem backup de `.env`, SSH, lista de extensoes do VS Code e Docker volumes.
