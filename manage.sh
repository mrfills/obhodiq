#!/bin/sh
# Obhodiq lifecycle manager for the mrfills 0.2.1 release.
set -eu
umask 077

version=0.2.1
assets=https://raw.githubusercontent.com/mrfills/obhodiq/v0.2.1/release-assets
cli=/usr/bin/obhodiq
config=/etc/config/obhodiq
state=/etc/obhodiq
lock=/var/run/obhodiq/command.lock
work=
backup=
locked=0
restore=0

fail() { printf '%s\n' "$*" >&2; exit 1; }
restore_data() {
  if [ -f "$backup/obhodiq.config" ]; then
    cp -p "$backup/obhodiq.config" "$config" || return 1
  fi
  if [ -d "$backup/state" ]; then
    mkdir -p "$state" && cp -pR "$backup/state/." "$state/" || return 1
  fi
  if [ -x "$cli" ]; then
    schedule="$(uci -q get obhodiq.main.update_schedule || true)"
    "$cli" set-update-schedule "${schedule:-never}" || return 1
  fi
}
cleanup() {
  rc=$?
  trap - EXIT
  if [ "$restore" = 1 ]; then
    if restore_data; then
      printf 'Настройки восстановлены. Проверь состояние пакетов.\n' >&2
    else
      printf 'Не удалось восстановить настройки автоматически.\n' >&2
    fi
    printf 'Копия настроек: %s\n' "$backup" >&2
  fi
  [ -z "$work" ] || rm -rf "$work"
  if [ "$locked" = 1 ] && [ -f "$lock/manage.$$" ]; then
    rm -f "$lock/manage.$$"
    rmdir "$lock" 2>/dev/null || :
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

[ -r /etc/openwrt_release ] && [ "$(id -u)" = 0 ] ||
  fail 'Запусти скрипт от root на OpenWrt.'
if command -v apk >/dev/null 2>&1; then
  manager=apk
elif command -v opkg >/dev/null 2>&1; then
  manager=opkg
else
  fail 'Не найдены apk и opkg.'
fi

installed_version() {
  case "$manager" in
    apk)
      apk info -e "$1" >/dev/null 2>&1 || return 0
      apk list --installed "$1" | awk -v p="$1-" 'index($1,p)==1 {print substr($1,length(p)+1); exit}'
      ;;
    opkg)
      opkg status "$1" | awk '/^Version: /{v=$2} /^Status: /&&$NF=="installed"{installed=1} END{if(installed) print v}'
      ;;
  esac
}

installed="$(installed_version obhodiq)"
installed_luci="$(installed_version luci-app-obhodiq)"
if [ -n "$installed$installed_luci" ]; then
  printf 'Obhodiq: %s; веб-интерфейс: %s.\n' "${installed:-нет}" "${installed_luci:-нет}"
  printf '1) Обновить до %s\n2) Удалить Obhodiq\n0) Отмена\nВыбор: ' "$version"
  read -r answer || fail 'Не выбран вариант. Ничего не изменено.'
  case "$answer" in
    1) action=upgrade ;;
    2)
      printf 'Удалить только Obhodiq? Podkop останется. Введи yes: '
      read -r answer || answer=
      [ "$answer" = yes ] || { echo 'Отменено.'; exit 0; }
      action=remove ;;
    0|'') echo 'Отменено.'; exit 0 ;;
    *) fail 'Неверный выбор. Ничего не изменено.' ;;
  esac
elif [ -e "$cli" ] || [ -e "$config" ] || [ -e "$state" ]; then
  fail 'Найдены файлы Obhodiq, но пакеты не зарегистрированы. Ничего не изменено.'
else
  action=install
fi

backup_settings() {
  backup="$(mktemp -d /root/obhodiq-backup.XXXXXX)"
  [ ! -f "$config" ] || cp -p "$config" "$backup/obhodiq.config"
  [ ! -d "$state" ] || cp -pR "$state" "$backup/state"
  printf 'Копия настроек (содержит данные подписки): %s\n' "$backup"
}

acquire_lock() {
  mkdir -p /var/run/obhodiq
  mkdir "$lock" 2>/dev/null || fail 'Obhodiq сейчас занят. Повтори после завершения обновления.'
  locked=1
  : > "$lock/manage.$$"
}

if [ "$action" = remove ]; then
  acquire_lock
  [ "$(installed_version obhodiq)" = "$installed" ] &&
    [ "$(installed_version luci-app-obhodiq)" = "$installed_luci" ] ||
    fail 'Пакеты изменились. Запусти скрипт снова.'
  backup_settings
  set --
  [ -z "$installed_luci" ] || set -- "$@" luci-app-obhodiq
  [ -z "$installed" ] || set -- "$@" obhodiq
  restore=1
  case "$manager" in
    apk) apk del "$@" ;;
    opkg) opkg remove "$@" ;;
  esac
  [ -z "$(installed_version obhodiq)$(installed_version luci-app-obhodiq)" ] ||
    fail 'Один из пакетов остался установлен.'
  restore=0
  printf 'Obhodiq удалён. Пакет и настройки Podkop не менялись.\n'
  exit 0
fi

command -v podkop >/dev/null 2>&1 || fail 'Сначала установи Podkop.'
if [ "$action" = upgrade ]; then
  if [ "$installed" = "$version" ] && [ "$installed_luci" = "$version" ]; then
    printf 'Версия %s уже установлена. Ничего не изменено.\n' "$version"
    exit 0
  fi
  for existing in "$installed" "$installed_luci"; do
    [ -n "$existing" ] || continue
    case "$manager" in
      apk)
        cmp="$(apk version -t "$existing" "$version")" || fail 'Не удалось сравнить версии.'
        case "$cmp" in '<'|'=') : ;; *) fail 'Установлена более новая версия. Понижение отменено.' ;; esac
        ;;
      opkg)
        opkg compare-versions "$existing" "<=" "$version" || fail 'Понижение версии или неизвестная версия. Обновление отменено.'
        ;;
    esac
  done
fi

fetch() {
  if ! wget -T 20 -O "$2" "$1"; then
    command -v curl >/dev/null 2>&1 && curl -fsSL --max-time 45 -o "$2" "$1" ||
      fail 'Не удалось скачать пакет. На роутере ничего не изменено.'
  fi
}
work="$(mktemp -d)"
cd "$work"
case "$manager" in
  apk)
    backend=obhodiq-0.2.1.apk
    ui=luci-app-obhodiq-0.2.1.apk
    backend_sha=95ef9c1cda49acc6224f72b2ad5bcb9780dc0d0d5f2aaeea00a4aa575fad9555
    ui_sha=3ac0f316c4706a7954c92a4b463a9e8bd1a8ff6a403ffed53a748cf5d3e45d8e
    ;;
  opkg)
    backend=obhodiq_0.2.1_all.ipk
    ui=luci-app-obhodiq_0.2.1_all.ipk
    backend_sha=d8dd70d3d5bd62e1f01eabdceb5aa24319f436bfb638ccfb23cf56a56cd02e7a
    ui_sha=b2acd1fc63614f91519760c8c55dc0dbd93ad7868a8b388451fec8c0f6694103
    ;;
esac
fetch "$assets/$backend" "$backend"
fetch "$assets/$ui" "$ui"
printf '%s  %s\n' "$backend_sha" "$backend" "$ui_sha" "$ui" |
  sha256sum -c - || fail 'Контрольная сумма не совпала. Ничего не установлено.'

acquire_lock
[ "$(installed_version obhodiq)" = "$installed" ] &&
  [ "$(installed_version luci-app-obhodiq)" = "$installed_luci" ] ||
  fail 'Пакеты изменились во время загрузки. Запусти скрипт снова.'
if [ "$action" = upgrade ]; then
  backup_settings
  restore=1
fi
case "$manager" in
  apk) apk add --allow-untrusted "./$backend" "./$ui" ;;
  opkg) opkg install "./$backend" "./$ui" ;;
esac
[ "$(installed_version obhodiq)" = "$version" ] &&
  [ "$(installed_version luci-app-obhodiq)" = "$version" ] ||
  fail 'Не удалось подтвердить установку обоих пакетов.'
if [ "$action" = upgrade ]; then
  restore_data || fail 'Не удалось восстановить настройки.'
  restore=0
fi
printf 'Готово: Obhodiq %s. Настройки расписания находятся в Сервисы → Obhodiq.\n' "$version"
