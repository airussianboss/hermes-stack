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
5. **Hermes WebUI** клонирует репозиторий в `~/hermes-webui`, подготавливает зависимости штатными bootstrap-функциями upstream и запускает интерфейс на `127.0.0.1:8787`. В Windows используется собственный bootstrap с managed runtime Hermes, без автоматического перехода в WSL.
6. **Автозапуск** настраивает фоновый gateway Hermes и WebUI после входа пользователя. Windows использует скрытые задачи Планировщика без сохранения пароля, Linux использует `systemd --user`, macOS использует `LaunchAgents`. Браузер и OpenCode автоматически не открываются.
7. **Tailscale** — официальный установщик на Linux, Homebrew Cask на macOS, `winget` на Windows.
8. **Handy** — Homebrew Cask на macOS, `.deb`/`.rpm`/AppImage на Linux, `winget` на Windows.
9. Печатает итоговую сводку и следующие шаги.

Установка идемпотентная: уже установленные компоненты пропускаются. Повторный запуск безопасен.

---

## Параметры

### `install.sh`

```bash
# только выбранные компоненты
curl -fsSL .../install.sh | bash -s -- --only opencode,hermes

# не запускать Hermes/WebUI сейчас, но настроить автозапуск на следующий вход
curl -fsSL .../install.sh | bash -s -- --no-start

# не настраивать автозапуск, существующие службы не удалять
curl -fsSL .../install.sh | bash -s -- --no-autostart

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
.\install.ps1 -SkipWebUIStart # не запускать WebUI сейчас
.\install.ps1 -NoStart # подготовить Hermes/WebUI и автозапуск, не запускать сейчас
.\install.ps1 -NoAutostart # не настраивать автозапуск, старые задачи оставить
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

- **Windows и Hermes WebUI.** Установщик использует нативный bootstrap с managed runtime Hermes и тот же `HERMES_HOME`, что Hermes Agent. Наличие WSL не создаёт отдельную Linux-установку. Windows-путь upstream остаётся экспериментальным. Подготовка использует актуальный managed runtime, а не `pip` внутри окружения Hermes.
- **Автозапуск после входа, не до входа.** Компьютер должен быть включён, пользователь должен войти в систему. Сон и выключение не поддерживают работу агента. Linux требует работающий пользовательский systemd; без него используйте `--no-autostart`. WSL-службы стартуют внутри запущенного дистрибутива, Windows-вход сам по себе WSL не запускает.
- **Существующие службы Linux/macOS сохраняются.** Установщик не перезаписывает найденные unit/plist и связанные лаунчеры. Если WebUI уже работает вручную, новый автозапуск настраивается на следующий вход без запуска второго сервера.
- **Повторный запуск.** `-NoStart` / `--no-start` не останавливает работающие процессы. `-NoAutostart` / `--no-autostart` не удаляет ранее созданные задачи. Нестандартный ручной запуск на том же порту может потребовать отдельного согласования, посторонние процессы не завершаются.
- **Ключи провайдера** настраиваются отдельно через `hermes setup` и OpenCode. Выдача и автоподключение WikiVibe в эту версию не входит. Никакие ключи не включены в репозиторий или стартовые скрипты.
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

## Проверка и управление автозапуском

```bash
python3 -m unittest discover -s tests -v
bash -n install.sh
```

Тесты работают в изоляции с подменёнными сетевыми командами и регистрацией служб. Они проверяют реальный Bash/PowerShell и сгенерированные unit/plist, не устанавливают стек. Проверки отдельных функций не заменяют установку на чистую ОС, повторный вход и чат с настроенным провайдером.

Windows хранит лаунчеры и журналы в `%LOCALAPPDATA%\hermes-stack\startup`.

```powershell
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
Get-ScheduledTask -TaskName "HermesStack-Gateway-$sid","HermesStack-WebUI-$sid"
# Отключить автозапуск без остановки текущих процессов
Disable-ScheduledTask -TaskName "HermesStack-Gateway-$sid"
Disable-ScheduledTask -TaskName "HermesStack-WebUI-$sid"
```

Linux использует `hermes-gateway.service` и `hermes-webui.service`.

```bash
systemctl --user status hermes-gateway.service hermes-webui.service
journalctl --user -u hermes-webui.service
systemctl --user disable hermes-gateway.service hermes-webui.service
```

macOS использует `~/Library/LaunchAgents/ai.hermes.gateway.plist` и `ai.hermes.webui.plist`.

```bash
launchctl print "gui/$(id -u)/ai.hermes.webui"
launchctl disable "gui/$(id -u)/ai.hermes.gateway"
launchctl disable "gui/$(id -u)/ai.hermes.webui"
```

## Лицензия

MIT. Скрипты лишь вызывают официальные установщики перечисленных проектов.
