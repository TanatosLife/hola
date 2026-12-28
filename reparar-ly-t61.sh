#!/usr/bin/env bash
# Deja ly como viene de fábrica y sin animaciones, paso a paso.
#   sudo bash reparar-ly-t61.sh
# Primero guarda un informe; lo que cambia queda respaldado.

set -u
[[ $EUID -eq 0 ]] || { echo "Ejecuta: sudo bash $0"; exit 1; }

SELLO="$(date +%Y%m%d-%H%M%S)"
RESPALDO="/var/backups/t61-ly-$SELLO"
INFORME="/var/log/t61-ly-$SELLO.txt"
LY=/etc/ly/config.ini
DROPINS=/etc/systemd/system/ly@.service.d
FALLOS=()

mkdir -p "$RESPALDO"
paso()  { printf '\n=== %s ===\n' "$1"; }
fallo() { echo "ERROR: $1"; FALLOS+=("$1"); }
ver()   { printf '\n--- %s ---\n' "$*"; "$@" 2>&1; }

paso "1/7 Informe de cómo está ahora"
{
    ver pacman -Q ly labwc linux-lts
    ver pacman -Qkk ly
    ver sh -c 'ldd /usr/bin/ly* | grep "not found" || echo "librerías completas"'
    ver cat "$LY"
    ver systemctl cat 'ly@tty1.service'
    ver systemctl list-unit-files 'ly*' 'getty*' 'display-manager*'
    ver systemctl list-units --all 'ly*' 'getty*'
    ver journalctl -b -u 'ly@*' -u 'getty@*' -u plymouth-quit --no-pager -n 80
    ver journalctl -b -1 -u 'ly@*' --no-pager -n 40
    ver tail -n 60 /var/log/ly.log
    ver ls -l /usr/share/wayland-sessions
    ver cat /proc/cmdline
    ver df -h / /tmp
} > "$INFORME"
echo "Guardado en $INFORME"

paso "2/7 Respaldo"
[[ -d /etc/ly ]] && cp -a /etc/ly "$RESPALDO/etc-ly"
[[ -d $DROPINS ]] && cp -a "$DROPINS" "$RESPALDO/ly-dropins"
[[ -f /etc/pam.d/ly ]] && cp -a /etc/pam.d/ly "$RESPALDO/pam-ly"
echo "Respaldo en $RESPALDO"

paso "3/7 Quitar todo lo añadido a ly (animaciones y sonido)"
rm -f "$DROPINS/t61.conf" "$DROPINS/t61-sonido.conf" /etc/ly/t61-barra.dur \
      /usr/local/lib/t61/{ly-salida,ly-barra,brillo,fundido}
rmdir "$DROPINS" 2>/dev/null
if compgen -G "$DROPINS/*.conf" >/dev/null; then
    echo "Quedan ajustes que no son míos en $DROPINS (ver informe)."
fi

paso "4/7 Restaurar la configuración original de ly"
paquete=""
version="$(pacman -Q ly 2>/dev/null | cut -d' ' -f2)"
for f in /var/cache/pacman/pkg/ly-"$version"-*.pkg.tar.*; do
    [[ -f $f && $f != *.sig ]] && paquete=$f
done
original="$(mktemp)"
if [[ -n $paquete ]] && bsdtar -xOf "$paquete" etc/ly/config.ini > "$original" && [[ -s $original ]]; then
    install -m 644 "$original" "$LY"
    echo "config.ini original restaurado."
elif [[ -f $LY ]]; then
    echo "No está el paquete en caché: solo desactivo animación y login_cmd."
    sed -i -E 's/^[[:space:]]*animation[[:space:]]*=.*/animation = none/
               s/^[[:space:]]*login_cmd[[:space:]]*=.*/login_cmd = null/' "$LY"
else
    fallo "no hay config.ini ni paquete en caché: ejecuta 'sudo pacman -Syu ly'"
fi
rm -f "$original"

paso "5/7 Un solo programa en tty1"
# si ly y getty comparten la consola, se pisan: media pantalla y teclas perdidas
for enlace in /etc/systemd/system/*.wants/ly@*.service; do
    [[ -e $enlace || -L $enlace ]] || continue
    systemctl disable "${enlace##*/}" || fallo "desactivar ${enlace##*/}"
done
systemctl disable getty@tty1.service || fallo "desactivar getty@tty1"
systemctl enable ly@tty1.service || fallo "activar ly@tty1"
systemctl daemon-reload

paso "6/7 Brillo y sesión"
# los fundidos anteriores pudieron dejar la pantalla muy oscura
command -v brightnessctl >/dev/null && brightnessctl -q -c backlight set 70%
[[ -x /usr/bin/labwc ]] || fallo "no existe /usr/bin/labwc"
compgen -G '/usr/share/wayland-sessions/labwc*.desktop' >/dev/null ||
    fallo "ly no tiene la sesión labwc (reinstala labwc)"

paso "7/7 Comprobación"
grep -E '^[[:space:]]*(animation|login_cmd)[[:space:]]*=' "$LY" 2>/dev/null
systemctl is-enabled ly@tty1.service getty@tty1.service
if (( ${#FALLOS[@]} )); then
    printf 'Pendiente: %s\n' "${FALLOS[@]}"
else
    echo "Sin errores. Reinicia con: sudo reboot"
fi

if [[ -n ${SUDO_USER:-} ]]; then
    casa="$(getent passwd "$SUDO_USER" | cut -d: -f6)"
    install -o "$SUDO_USER" -m 600 "$INFORME" "$casa/informe-ly.txt" &&
        echo "Copia del informe: $casa/informe-ly.txt"
fi
