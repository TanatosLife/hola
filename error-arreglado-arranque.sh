#!/usr/bin/env bash
# Pantalla de carga (Plymouth) y fundidos del gestor de sesiones (ly)
#   sudo bash arranque-t61.sh              instalar
#   sudo bash arranque-t61.sh --deshacer   quitar

set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Ejecuta: sudo bash $0"; exit 1; }
trap 'echo "ERROR en la línea $LINENO. No reinicies sin revisar el mensaje (o usa --deshacer)."' ERR

TEMA=/usr/share/plymouth/themes/t61
LIB=/usr/local/lib/t61
HOOK=/etc/mkinitcpio.conf.d/zz-plymouth.conf
SALIDA=/etc/systemd/system/t61-splash-salida.service
DROPIN=/etc/systemd/system/ly@.service.d/t61.conf
LY=/etc/ly/config.ini
PARAMS="quiet splash loglevel=3 rd.udev.log_level=3 systemd.show_status=false"

LIMINE=""
for f in /boot/limine.conf /boot/limine/limine.conf; do
    if [[ -f $f ]]; then LIMINE=$f; break; fi
done

if [[ ${1:-} == --deshacer ]]; then
    systemctl disable t61-splash-salida.service 2>/dev/null || true
    rm -f "$SALIDA" "$DROPIN" "$HOOK"
    rm -rf "$TEMA" "$LIB"
    [[ -f $LY ]] && sed -i "s|^login_cmd = $LIB/.*|login_cmd = null|" "$LY"
    if [[ -n $LIMINE && -f $LIMINE.antes-t61 ]]; then mv "$LIMINE.antes-t61" "$LIMINE"; fi
    systemctl daemon-reload
    mkinitcpio -P
    echo "Cambios quitados. Si activaste ly con este script, sigue activado."
    exit 0
fi

# ---------- comprobaciones antes de tocar nada ----------
[[ -n $LIMINE ]] || { echo "No encuentro limine.conf."; exit 1; }
grep -qiE '^[[:space:]]*(kernel_)?cmdline[[:space:]]*:' "$LIMINE" ||
    { echo "$LIMINE no tiene líneas 'cmdline:'. Envíame ese archivo."; exit 1; }
HOOKS_ACTUALES="$(cat /etc/mkinitcpio.conf /etc/mkinitcpio.conf.d/*.conf 2>/dev/null | grep -E '^HOOKS=' | tail -n1)"
[[ $HOOKS_ACTUALES =~ [\ \(](udev|systemd)[\ \)] ]] ||
    { echo "No reconozco tus HOOKS de mkinitcpio: $HOOKS_ACTUALES"; exit 1; }

pacman -S --needed plymouth ly python

# ---------- 1. Tema de la barra de carga ----------
mkdir -p "$TEMA" "$LIB"
python3 - "$TEMA" <<'EOF'
import struct, sys, zlib

def png(nombre, ancho, alto, gris):
    def bloque(tipo, datos):
        return struct.pack(">I", len(datos)) + tipo + datos + struct.pack(">I", zlib.crc32(tipo + datos))
    filas = (b"\0" + bytes((gris, gris, gris)) * ancho) * alto
    with open(f"{sys.argv[1]}/{nombre}", "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n"
                + bloque(b"IHDR", struct.pack(">IIBBBBB", ancho, alto, 8, 2, 0, 0, 0))
                + bloque(b"IDAT", zlib.compress(filas))
                + bloque(b"IEND", b""))

png("caja.png", 196, 40, 230)
png("bloque.png", 11, 24, 20)
EOF

cat > "$TEMA/t61.plymouth" <<EOF
[Plymouth Theme]
Name=T61
Description=Barra de carga sencilla
ModuleName=script

[script]
ImageDir=$TEMA
ScriptFile=$TEMA/t61.script
EOF

cat > "$TEMA/t61.script" <<'EOF'
Window.SetBackgroundTopColor(0.086, 0.086, 0.086);
Window.SetBackgroundBottomColor(0.086, 0.086, 0.086);

total = 11;
x = Math.Int(Window.GetX() + Window.GetWidth() / 2 - 98);
y = Math.Int(Window.GetY() + Window.GetHeight() / 2 - 20);

caja = Sprite(Image("caja.png"));
caja.SetPosition(x, y, 1);
caja.SetOpacity(0);

imagen = Image("bloque.png");
for (i = 0; i < total; i++) {
    bloque[i] = Sprite(imagen);
    bloque[i].SetPosition(x + 8 + i * 17, y + 8, 2);
    bloque[i].SetOpacity(0);
}

opacidad = 0;
cuadros = 0;
avance = 0;
saliendo = 0;

fun progreso(duracion, p) {
    if (p > global.avance) global.avance = p;
}

fun mensaje(texto) {
    if (texto == "t61-salir") global.saliendo = 1;
}

fun dibujar() {
    global.cuadros++;
    if (global.saliendo) {
        global.opacidad -= 0.04;
        global.avance = 1;
    } else {
        global.opacidad += 0.04;
    }
    if (global.opacidad > 1) global.opacidad = 1;
    if (global.opacidad < 0) global.opacidad = 0;

    # avanza aunque el sistema no informe progreso (unos 12 s, a 50 cuadros/s)
    parte = global.cuadros / 600;
    if (parte > 0.9) parte = 0.9;
    if (global.avance > parte) parte = global.avance;
    llenos = Math.Int(parte * total + 0.5);

    caja.SetOpacity(global.opacidad);
    for (i = 0; i < total; i++) {
        if (i < llenos) bloque[i].SetOpacity(global.opacidad);
        else bloque[i].SetOpacity(0);
    }
}

Plymouth.SetBootProgressFunction(progreso);
Plymouth.SetMessageFunction(mensaje);
Plymouth.SetRefreshFunction(dibujar);
EOF

# Aviso para desvanecer la barra antes de que Plymouth se cierre
cat > "$SALIDA" <<'EOF'
[Unit]
Description=Fundido de salida de la pantalla de carga
After=plymouth-start.service systemd-user-sessions.service
Before=plymouth-quit.service plymouth-quit-wait.service

[Service]
Type=oneshot
ExecStart=-/usr/bin/plymouth display-message --text=t61-salir
ExecStart=/usr/bin/sleep 0.7

[Install]
WantedBy=multi-user.target
EOF

# ---------- 2. Fundidos de ly (cambiando la paleta de la consola) ----------
cat > "$LIB/fundido" <<'EOF'
#!/usr/bin/env bash
# Uso: fundido negro|entrar|salir /dev/ttyN
tty="${2:-/dev/tty}"
[[ -w $tty ]] || exit 0
colores=(000000 aa0000 00aa00 aa5500 0000aa aa00aa 00aaaa aaaaaa
         555555 ff5555 55ff55 ffff55 5555ff ff55ff 55ffff ffffff)

nivel() {   # 0 = negro, 10 = colores normales
    local i c salida=""
    for i in "${!colores[@]}"; do
        c=${colores[i]}
        salida+=$(printf '\\e]P%X%02x%02x%02x' "$i" \
            $((16#${c:0:2} * $1 / 10)) $((16#${c:2:2} * $1 / 10)) $((16#${c:4:2} * $1 / 10)))
    done
    printf '%b' "$salida" > "$tty"
}
restaurar() { printf '\e]R' > "$tty"; }

case $1 in
    negro)  nivel 0 ;;
    entrar) trap restaurar EXIT
            nivel 0; sleep 0.3
            for n in 1 2 3 4 5 6 7 8 9 10; do nivel "$n"; sleep 0.04; done ;;
    salir)  trap restaurar EXIT
            for n in 9 8 7 6 5 4 3 2 1 0; do nivel "$n"; sleep 0.04; done
            printf '\e[2J\e[H' > "$tty" ;;
esac
EOF
# login_cmd debe terminar con exec "$@" o la sesión no arranca
if [[ ! -e $LIB/ly-barra ]]; then
    printf '#!/bin/sh\n%s/fundido salir /dev/tty 2>/dev/null\nexec "$@"\n' "$LIB" > "$LIB/ly-salida"
    chmod 755 "$LIB/ly-salida"
fi
chmod 755 "$LIB/fundido"

mkdir -p "${DROPIN%/*}"
cat > "$DROPIN" <<EOF
[Unit]
After=plymouth-quit-wait.service

[Service]
ExecStartPre=-$LIB/fundido negro /dev/%I
ExecStartPost=-$LIB/fundido entrar /dev/%I
EOF

if [[ -f $LY ]] && grep -qE '^#?[[:space:]]*login_cmd[[:space:]]*=[[:space:]]*(null)?[[:space:]]*$' "$LY"; then
    sed -i -E "s|^#?[[:space:]]*login_cmd[[:space:]]*=[[:space:]]*(null)?[[:space:]]*$|login_cmd = $LIB/ly-salida|" "$LY"
else
    echo "Aviso: no cambio login_cmd de ly; no habrá fundido de salida."
fi

# ---------- 3. Asegurar que ly está activado ----------
if ! compgen -G '/etc/systemd/system/*.wants/ly*.service' >/dev/null &&
   [[ ! -e /etc/systemd/system/display-manager.service ]]; then
    echo "ly está instalado pero no parece activado."
    read -rp "¿Activarlo en tty1? [s/N] " r
    if [[ $r == [sS]* ]]; then
        systemctl disable getty@tty1.service
        systemctl enable ly@tty1.service
    fi
fi

# ---------- 4. Initramfs y gestor de arranque ----------
cat > "$HOOK" <<'EOF'
MODULES+=(i915)
if [[ " ${HOOKS[*]} " != *" plymouth "* ]]; then
    _nuevos=()
    for _h in "${HOOKS[@]}"; do
        _nuevos+=("$_h")
        [[ $_h == udev || $_h == systemd ]] && _nuevos+=(plymouth)
    done
    HOOKS=("${_nuevos[@]}")
fi
EOF

systemctl daemon-reload
systemctl enable t61-splash-salida.service
plymouth-set-default-theme t61
mkinitcpio -P

[[ -f $LIMINE.antes-t61 ]] || cp "$LIMINE" "$LIMINE.antes-t61"
for p in $PARAMS; do
    sed -i -E "/^[[:space:]]*(kernel_)?cmdline[[:space:]]*:/I { / ${p//./\\.}( |\$)/! s/[[:space:]]*\$/ $p/ }" "$LIMINE"
done

echo
echo "Listo. Reinicia para verlo. Con la tecla Esc puedes ver el texto del arranque."
