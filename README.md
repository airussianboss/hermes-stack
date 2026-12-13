# Hermes Stack — установка всего стека одной командой

Репозиторий-установщик для стека:

| Компонент | Что ставится |
|---|---|
| [OpenCode v2](https://opencode.ai) | CLI-агент, бинарник в `~/.opencode/bin` |
| [Hermes Agent](https://github.com/NousResearch/hermes-agent) | агент Nous Research + команда `hermes` |
| [Hermes WebUI](https://github.com/nesquena/hermes-webui) | веб-интерфейс к Hermes на `http://127.0.0.1:8787` |
| [Tailscale](https://github.com/tailscale/tailscale) | приватная сеть WireGuard |
| [Handy](https://github.com/cjpais/handy) | локальная расшифровка речи (speech-to-text) |

---

## Одна команда

### Linux / macOS / WSL2

```bash
curl -fsSL https://raw.githubusercontent.com/airussianboss/hermes-stack/main/install.sh | bash
```

### Windows (PowerShell)

```powershell
irm https://raw.githubusercontent.com/airussianboss/hermes-stack/main/install.ps1 | iex
```

> Замените `airussianboss` на свой GitHub-логин после создания репозитория.
> Имя репозитория в примере — `hermes-stack`.

Всё, ссылка на этот репозиторий — это и есть «одна ссылка». Человек открывает README,
копирует одну команду, и установщик сам скачивает и ставит все компоненты.

---

## Что делает установщик

1. Определяет ОС, архитектуру и пакетный менеджер.
2. Ставит недостающие базовые утилиты (`curl`, `git`, Python/Python venv).
3. **OpenCode** — официальный установщик v2, затем добавляет `~/.opencode/bin` в `PATH`.
4. **Hermes Agent** — официальный установщик в неинтерактивном режиме, добавляет `~/.local/bin` и `~/.hermes/bin` в `PATH`.
5. **Hermes WebUI** — клонирует репозиторий в `~/hermes-webui` и запускает через `ctl.sh start`.
6. **Tailscale** — официальный установщик на Linux, Homebrew Cask на macOS, `winget` на Windows.
7. **Handy** — Homebrew Cask на macOS, `.deb`/`.rpm`/AppImage на Linux, `winget` на Windows.
8. Печатает итоговую сводку и следующие шаги.

Установка идемпотентная: уже установленные компоненты пропускаются. Повторный запуск безопасен.

---

## Параметры

### `install.sh`

```bash
# только выбранные компоненты
curl -fsSL .../install.sh | bash -s -- --only opencode,hermes

# не запускать WebUI после установки
curl -fsSL .../install.sh | bash -s -- --no-start

# переустановить/обновить всё
curl -fsSL .../install.sh | bash -s -- --force

# посмотреть, что будет сделано, ничего не меняя
curl -fsSL .../install.sh | bash -s -- --dry-run
```

Доступные имена: `opencode`, `hermes`, `webui`, `tailscale`, `handy`, `all`.

### `install.ps1`

Запуск из файла (удобнее, если нужны параметры):

```powershell
.\install.ps1 -Only opencode,hermes
.\install.ps1 -NoWebUI
.\install.ps1 -SkipWebUIStart
.\install.ps1 -Force
.\install.ps1 -DryRun
```

---

## После установки

```bash
# Hermes: выбрать провайдера и модель
hermes setup

# Tailscale: авторизоваться
tailscale up

# OpenCode
opencode

# Hermes WebUI
# открыть http://127.0.0.1:8787
```

Handy — GUI-приложение. После первого запуска нужно выдать разрешения:
микрофон (и Accessibility на macOS).

Новый терминал нужен, чтобы подхватился обновлённый `PATH`. Либо:

```bash
source ~/.bashrc    # или ~/.zshrc
```

---

## Важные оговорки

- **Windows и Hermes WebUI.** Официально bootstrap WebUI поддерживает Linux, macOS и WSL2.
  `install.ps1` ставит WebUI в WSL, если дистрибутив уже установлен, либо пытается использовать
  готовое Python-окружение Hermes Agent. Если ни того, ни другого нет, компонент будет помечен
  как пропущенный: установите WSL (`wsl --install -d Ubuntu`), перезагрузитесь и запустите
  установщик снова.
- **Tailscale и Handy на Windows** ставятся в саму Windows через `winget`, а не в WSL.
- **Handy** — GUI-приложение, поэтому в полностью «тихом» режиме могут остаться системные
  разрешения и первый запуск.
- **`curl | bash` выполняет удалённый код.** Если не доверяете, сначала скачайте и посмотрите:

  ```bash
  curl -fsSL .../install.sh -o install.sh
  less install.sh
  bash install.sh
  ```

- Для приватного репозитория `raw.githubusercontent.com` потребует токен. Проще сделать
  репозиторий публичным или использовать `git clone` + локальный запуск.

---

## Как создать репозиторий и залить

Репозиторий уже инициализирован локально. Осталось создать его на GitHub.

### Вариант A — через GitHub CLI

```powershell
winget install --id GitHub.cli -e
gh auth login
cd hermes-stack
gh repo create hermes-stack --public --source=. --remote=origin --push
```

### Вариант B — через сайт GitHub

1. Создайте пустой репозиторий `hermes-stack` на https://github.com/new (без README).
2. Выполните:

```powershell
cd hermes-stack
git remote add origin https://github.com/airussianboss/hermes-stack.git
git push -u origin main
```

3. Замените `airussianboss` в `README.md`, `install.ps1` и `install.sh`:

```powershell
(Get-Content README.md) -replace 'airussianboss', 'ваш-логин' | Set-Content README.md
(Get-Content install.ps1) -replace 'airussianboss', 'ваш-логин' | Set-Content install.ps1
(Get-Content install.sh) -replace 'airussianboss', 'ваш-логин' | Set-Content install.sh
git add .
git commit -m "Set repository owner"
git push
```

После этого команда из начала README будет рабочей.

---

## Структура

```
hermes-stack/
├── install.sh    # Linux / macOS / WSL2
├── install.ps1   # Windows (PowerShell 5.1+)
└── README.md
```

## Лицензия

MIT. Скрипты лишь вызывают официальные установщики перечисленных проектов.
