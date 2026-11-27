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

Авторы проверяли Ubuntu с WSL и обычную Ubuntu 24.04. Если WSL2 не запускается, отдельная локальная виртуальная машина Ubuntu x86_64 с Docker Engine — возможный вариант. Этот вариант требует отдельной проверки. USB остаётся подключённым к Windows. [Ubuntu](https://ubuntu.com/download/desktop) · [Docker Engine для Ubuntu](https://docs.docker.com/engine/install/ubuntu/)

Следующий пример для терминала Ubuntu использует Dockerfile автора, чтобы собрать нужную ветку вместе с зависимостями. Для выполнения команд нужен работающий Docker Engine с доступом из текущего терминала. Скопируйте только `Jarvis-personal.zip` и `device.json` с Windows в личную папку `~/jarvis-sign` в Ubuntu. Распакуйте архив на файловой системе Linux, чтобы сохранить права исполняемых файлов.

```bash
mkdir -p -m 700 ~/jarvis-sign
git clone --branch feat/experimental-watchos https://github.com/oacevedo/xtool.git ~/xtool-watch
git -C ~/xtool-watch checkout --detach c46cd6a323d61f693ebe7354f5dcd91918e21f36
docker build --target xtool -t jarvis-xtool ~/xtool-watch
docker run --rm jarvis-xtool xtool dev sign-watch --help
```

Для бесплатного Apple Account при первом входе на сайте Apple Developer примите соглашение. В команде `xtool auth` выберите режим `Password` и свою Personal Team. Вход, подтверждение двухфакторной аутентификации и подпись выполняются в локальном терминале. Именованный том Docker сохраняет данные авторизации между запусками. [Учётная запись Apple Developer](https://developer.apple.com/help/account/basics/about-your-developer-account/) · [Инструкция по подписи и настройке SDK](https://github.com/oacevedo/xtool/blob/c46cd6a323d61f693ebe7354f5dcd91918e21f36/Documentation/xtool.docc/WatchOS.md)

```bash
cd ~/jarvis-sign
mkdir Payload
unzip -q Jarvis-personal.zip 'Jarvis Watch App.app/*' -d Payload
docker run --rm -it -v jarvis-xtool-home:/root jarvis-xtool xtool auth
docker run --rm -it -v jarvis-xtool-home:/root -v "$PWD:/work" jarvis-xtool \
  xtool dev sign-watch '/work/Payload/Jarvis Watch App.app' --device-info /work/device.json
```

Дождитесь сообщения об успешной подписи. При конфликте сертификата инструмент остановится и сохранит действующий сертификат. Если xtool запросит SDK, используйте руководство автора и официальный образ Xcode с сайта Apple. Упакуйте подписанные файлы из того же каталога после проверки обоих профилей. Для команд упаковки нужны `zip` и `unzip`.

```bash
test -s 'Payload/Jarvis Watch App.app/embedded.mobileprovision' &&
  test -s 'Payload/Jarvis Watch App.app/PlugIns/Jarvis Widget.appex/embedded.mobileprovision' &&
  zip -qry Jarvis-signed.ipa Payload
```

## 4. Установить и проверить на часах

Скопируйте `Jarvis-signed.ipa` в свою папку загрузок Windows. В PowerShell вернитесь в каталог `xtool-watch` из первого шага. Разблокируйте iPhone и часы. Подключите iPhone кабелем и выполните команду.

```powershell
.\.watchos\venv\Scripts\python.exe tools\watchos\watch_device.py --install "$env:USERPROFILE\Downloads\Jarvis-signed.ipa"
```

Инструмент проверит появление приложения в реестре часов. Откройте «Джарвис» на часах, разрешите доступ к микрофону, произнесите короткий вопрос и дождитесь ответа. Добавьте виджет на совместимый циферблат и проверьте запуск касанием. Профили бесплатной Personal Team действуют семь дней. Для продления снова подпишите свежую распаковку персонального архива и повторите установку. [Ограничения бесплатной учётной записи Apple](https://developer.apple.com/help/account/basics/about-your-developer-account/)
