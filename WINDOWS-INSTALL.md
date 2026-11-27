# Установка «Джарвиса» на личные Apple Watch с Windows

Для бесплатной установки нужны сборка для физических часов, бесплатная учётная запись Apple Developer и сопряжённый iPhone с USB-кабелем для передачи данных. Сборку делает GitHub Actions. Для личной подписи используется Linux на своём ПК, а Windows передаёт приложение на часы через iPhone.

Способ экспериментальный. Автор проверил Windows и Ubuntu в WSL с Apple Watch Ultra 2. Другой разработчик установил приложение с бесплатным аккаунтом на Series 7 с watchOS 26.6. Работу расширения WidgetKit отдельно подтвердили на Ultra 2. Установка именно «Джарвиса» с виджетом на Series 10 с бесплатным аккаунтом пока требует проверки на устройстве. [Инструмент и результаты автора](https://github.com/xtool-org/xtool/pull/350) · [Проверка на Series 7](https://github.com/xtool-org/xtool/pull/350#issuecomment-6465430691) · [Проверка виджета](https://github.com/xtool-org/xtool/pull/350#issuecomment-6580033689)

## 1. Подключить часы через iPhone

Установите приложение Apple Devices для Windows, если его ещё нет. Подключите разблокированный iPhone кабелем и подтвердите «Доверять». Убедитесь, что iPhone появился в Apple Devices. Часы должны быть разблокированы и находиться рядом. Инструмент рассчитан на один экземпляр Apple Watch в списке сопряжённых часов iPhone. [Apple Devices для Windows](https://support.apple.com/guide/devices-windows/welcome/windows)

Откройте PowerShell в личной папке вне публичного репозитория приложения. Следующие команды используют Git и Python 3.12. Команда для часов есть в указанной версии экспериментальной ветки.

```powershell
git clone --branch feat/experimental-watchos https://github.com/oacevedo/xtool.git xtool-watch
Set-Location xtool-watch
git checkout --detach c46cd6a323d61f693ebe7354f5dcd91918e21f36
py -3.12 -m venv .watchos\venv
.\.watchos\venv\Scripts\python.exe -m pip install -r tools\watchos\requirements.txt
.\.watchos\venv\Scripts\python.exe tools\watchos\watch_device.py --pair --device-info .watchos\device.json
```

Подтвердите отдельный запрос доверия на часах. Если запрос истёк до подтверждения и файл ещё не создался, повторите последнюю команду. Файл `.watchos\device.json` создаётся один раз. Сохраните папку `.watchos` приватно. Для следующей проверки связи запустите `watch_device.py` тем же Python без аргументов.

На часах включите «Настройки → Конфиденциальность и безопасность → Режим разработчика». После перезапуска подтвердите включение. Если пункт на часах скрыт, сначала выполните в том же PowerShell следующую команду. [Инструкция автора по USB и доверию](https://github.com/oacevedo/xtool/blob/c46cd6a323d61f693ebe7354f5dcd91918e21f36/tools/watchos/README.md)

```powershell
.\.watchos\venv\Scripts\python.exe tools\watchos\watch_device.py --reveal-developer-mode
```

## 2. Добавить адрес сервера и токен

Скачайте артефакт `Jarvis-watchOS-device-unsigned` из успешной сборки GitHub Actions. Распакуйте внешний архив один раз. Внутри лежит `Jarvis-watchOS-device-unsigned.zip`. Откройте PowerShell в каталоге исходников «Джарвиса». В примере оба архива находятся в папке загрузок пользователя.

```powershell
py -3.12 tools\configure_device.py "$env:USERPROFILE\Downloads\Jarvis-watchOS-device-unsigned.zip" "$env:USERPROFILE\Downloads\Jarvis-personal.zip"
```

Введите в локальном терминале базовый HTTPS-адрес, доступный с часов, и `API_TOKEN` вашего сервера. Программа скрывает ввод. Выходной архив уже содержит этот токен. Храните его, подписанный IPA и файлы сопряжения на своих устройствах.

## 3. Подписать приложение и виджет на своём ПК

Для подписи подойдёт локальная Ubuntu x86_64. Windows продолжает работать с iPhone по USB. В разделе GitHub Actions найдите успешный запуск **Build local Linux watchOS signing tool**. Скачайте артефакт `xtool-watch-linux-x86_64`. В нём лежат инструмент и файл контрольной суммы. При необходимости запустите workflow в своём публичном форке. Он собирает инструмент из закреплённой версии исходников. [Сборки инструмента](https://github.com/zong1235585/jarvis-watch/actions/workflows/linux-signing-tool.yml) · [Исходный код инструмента](https://github.com/oacevedo/xtool/tree/c46cd6a323d61f693ebe7354f5dcd91918e21f36)

На своей Ubuntu скопируйте скачанный ZIP в пустой личный каталог. Команды требуют `zip` и `unzip` (в Ubuntu их можно установить через `sudo apt install zip unzip`). Выполните команды в этом каталоге. Продолжайте после успешной проверки контрольной суммы.

```bash
unzip -q xtool-watch-linux-x86_64.zip
sha256sum --check SHA256SUMS
chmod 700 xtool-x86_64.AppImage
./xtool-x86_64.AppImage --appimage-extract >/dev/null
install -d -m 700 ~/.local/opt/jarvis-xtool
cp -a squashfs-root/. ~/.local/opt/jarvis-xtool/
~/.local/opt/jarvis-xtool/AppRun dev sign-watch --help
```

После **OK** у контрольной суммы и появления справки создайте на Ubuntu личный каталог командой `mkdir -p -m 700 ~/jarvis-sign`. Скопируйте туда с Windows `Jarvis-personal.zip` и `device.json`. Распаковка приложения на файловой системе Linux сохранит права исполняемых файлов.

Зарегистрируйте бесплатную учётную запись на сайте Apple Developer и примите соглашение. В локальном терминале запустите `xtool auth` командой ниже, выберите режим **Password** и свою **Personal Team**. Ввод пароля, двухфакторное подтверждение и подпись выполняются в этой локальной среде. Сохраните Ubuntu и её домашний каталог для продления профиля. [Условия бесплатной учётной записи Apple](https://developer.apple.com/help/account/basics/about-your-developer-account/) · [Инструкция автора инструмента](https://github.com/oacevedo/xtool/blob/c46cd6a323d61f693ebe7354f5dcd91918e21f36/Documentation/xtool.docc/WatchOS.md)

```bash
cd ~/jarvis-sign
xtool="$HOME/.local/opt/jarvis-xtool/AppRun"
"$xtool" auth
```

После входа выполните команды ниже. Каждый запуск создаёт новую рабочую копию, чтобы можно было повторить подпись после истечения профиля. При конфликте с имеющимся сертификатом инструмент остановится и сохранит действующий сертификат.

```bash
(
  set -eu
  umask 077
  cd ~/jarvis-sign
  signing_dir=$(mktemp -d "$PWD/sign.XXXXXXXX")
  mkdir "$signing_dir/Payload"
  unzip -q Jarvis-personal.zip 'Jarvis Watch App.app/*' -d "$signing_dir/Payload"
  app="$signing_dir/Payload/Jarvis Watch App.app"
  "$HOME/.local/opt/jarvis-xtool/AppRun" dev sign-watch "$app" --device-info "$PWD/device.json"
  test -s "$app/embedded.mobileprovision"
  test -s "$app/PlugIns/Jarvis Widget.appex/embedded.mobileprovision"
  cd "$signing_dir"
  zip -qry Jarvis-signed.ipa Payload
  echo "Подписанный файл: $PWD/Jarvis-signed.ipa"
)
```

## 4. Установить и проверить на часах

Скопируйте `Jarvis-signed.ipa` в свою папку загрузок Windows. В PowerShell вернитесь в каталог `xtool-watch` из первого шага. Разблокируйте iPhone и часы. Подключите iPhone кабелем и выполните команду.

```powershell
.\.watchos\venv\Scripts\python.exe tools\watchos\watch_device.py --install "$env:USERPROFILE\Downloads\Jarvis-signed.ipa"
```

Инструмент проверит появление приложения в реестре часов. Откройте «Джарвис» на часах, разрешите доступ к микрофону, произнесите короткий вопрос и дождитесь ответа. Добавьте виджет на совместимый циферблат и проверьте запуск касанием. Профили бесплатной Personal Team действуют семь дней. Для продления снова подпишите свежую распаковку персонального архива и повторите установку. [Ограничения бесплатной учётной записи Apple](https://developer.apple.com/help/account/basics/about-your-developer-account/)
