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

> Команды уже указывают на этот репозиторий: [github.com/airussianboss/hermes-stack](https://github.com/airussianboss/hermes-stack).
> Если будете форкать, замените `airussianboss` на свой логин в `README.md`, `install.sh` и `install.ps1`.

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

## Репозиторий

Готовый репозиторий: **[github.com/airussianboss/hermes-stack](https://github.com/airussianboss/hermes-stack)**.
Ветка `main`, установщики уже залиты, команда из начала README рабочая.

### Как обновить файлы

```powershell
git clone https://github.com/airussianboss/hermes-stack.git
cd hermes-stack
# ...правки...
git add .
git commit -m "Update installers"
git push
```

`raw.githubusercontent.com` кэширует файлы около 5 минут — если после `git push`
по ссылке всё ещё старый код, подождите или добавьте `?v=2` к URL.

### Как сделать свой форк

1. Нажмите **Fork** на странице репозитория.
2. Замените `airussianboss` на свой логин в `README.md`, `install.sh` и `install.ps1`.
3. Закоммитьте и запушьте — ваша ссылка готова.

---

## Структура

```
hermes-stack/
├── install.sh     # Linux / macOS / WSL2
├── install.ps1    # Windows (PowerShell 5.1+)
├── README.md
├── LICENSE        # MIT
├── .gitattributes # LF для .sh, чтобы скрипт не ломался на Linux
└── .gitignore
```

## Лицензия

MIT. Скрипты лишь вызывают официальные установщики перечисленных проектов.
