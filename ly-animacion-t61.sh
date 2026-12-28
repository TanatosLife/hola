#!/usr/bin/env bash
# Barra animada dentro de ly 1.4 (al aparecer y al iniciar sesión)
#   sudo bash ly-animacion-t61.sh              instalar
#   sudo bash ly-animacion-t61.sh --deshacer   quitar

set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Ejecuta: sudo bash $0"; exit 1; }

LY=/etc/ly/config.ini
DUR=/etc/ly/t61-barra.dur
LIB=/usr/local/lib/t61
RESPALDO=$LY.antes-anim

[[ -f $LY ]] || { echo "No encuentro $LY."; exit 1; }

# cambia una clave de config.ini (la añade si no existe)
poner() {
    if grep -qE "^#?[[:space:]]*$1[[:space:]]*=" "$LY"; then
        sed -i -E "s|^#?[[:space:]]*$1[[:space:]]*=.*|$1 = $2|" "$LY"
    else
        printf '%s = %s\n' "$1" "$2" >> "$LY"
    fi
}

if [[ ${1:-} == --deshacer ]]; then
    [[ -f $RESPALDO ]] && mv "$RESPALDO" "$LY"
    # el respaldo podría apuntar a la salida antigua, que no lanzaba la sesión
    sed -i "s|^login_cmd = $LIB/.*|login_cmd = null|" "$LY"
    rm -f "$DUR" "$LIB/ly-salida" "$LIB/ly-barra"
    echo "Animación quitada."
    exit 0
fi

ACTUAL="$(sed -n -E 's/^[[:space:]]*login_cmd[[:space:]]*=[[:space:]]*//p' "$LY" | tail -n1)"
if [[ -n $ACTUAL && $ACTUAL != null && $ACTUAL != "$LIB/ly-salida" ]]; then
    echo "Ya tienes un login_cmd propio ($ACTUAL); no lo sustituyo."
    exit 1
fi

command -v python3 >/dev/null || { echo "Falta python3."; exit 1; }
mkdir -p "$LIB"

# ---------- 1. Animación de entrada en formato .dur ----------
python3 - "$DUR" <<'EOF'
import gzip, json, sys

ANCHO, ALTO, CLARO = 34, 3, 254      # 254 = gris claro, 0 = fondo

def cuadro(ancho_visible, llenos):
    izq = (ANCHO - ancho_visible) // 2
    fondo = [[CLARO if izq <= x < izq + ancho_visible else 0
              for x in range(ANCHO)] for _ in range(ALTO)]
    for n in range(llenos):          # bloques oscuros de la barra
        for x in (1 + n * 3, 2 + n * 3):
            fondo[1][x] = 0
    return fondo

pasos = [(cuadro(0, 0), 0.8)]                                   # espera
pasos += [(cuadro(w, 0), 0.0) for w in range(4, ANCHO + 1, 5)]  # aparece
pasos += [(cuadro(ANCHO, n), 0.03) for n in range(1, 12)]       # carga
pasos += [(cuadro(ANCHO, 11), 0.2)]
pasos += [(cuadro(w, 0), 0.0) for w in range(ANCHO - 5, 0, -5)] # desaparece
pasos += [(cuadro(0, 0), 30.0)]                                 # no se repite

frames = [{
    "frameNumber": i + 1,
    "delay": espera,
    "contents": [" " * ANCHO] * ALTO,
    "colorMap": [[[0, fondo[y][x]] for y in range(ALTO)] for x in range(ANCHO)],
} for i, (fondo, espera) in enumerate(pasos)]

pelicula = {"DurMovie": {
    "formatVersion": 7, "colorFormat": "256", "encoding": "utf-8",
    "framerate": 25.0, "columns": ANCHO, "lines": ALTO, "frames": frames}}

with gzip.open(sys.argv[1], "wt", encoding="utf-8") as f:
    json.dump(pelicula, f)
EOF
chmod 644 "$DUR"

# ---------- 2. Barra de salida (dibujada en la consola) ----------
cat > "$LIB/ly-barra" <<'EOF'
#!/usr/bin/env bash
tty=/dev/tty
[[ $(tty < "$tty" 2>/dev/null) ]] || exit 0
read -r filas columnas < <(stty size < "$tty") || exit 0
fila=$(( filas / 2 ))
trap 'printf "\e[0m\e[2J\e[H\e[?25h" > "$tty"' EXIT

barra() {   # barra ANCHO BLOQUES
    local f col=$(( (columnas - $1) / 2 + 1 ))
    printf '\e[0m\e[2J' > "$tty"
    (( $1 > 0 )) || return 0
    for f in 0 1 2; do
        printf '\e[%d;%dH\e[47m%*s' $(( fila + f )) "$col" "$1" '' > "$tty"
    done
    for (( f = 0; f < $2; f++ )); do
        printf '\e[%d;%dH\e[40m  ' $(( fila + 1 )) $(( col + 1 + f * 3 )) > "$tty"
    done
}

printf '\e[?25l' > "$tty"
for w in 4 9 14 19 24 29 34; do barra "$w" 0; sleep 0.04; done
for n in 2 4 6 8 10 11; do barra 34 "$n"; sleep 0.06; done
for w in 29 24 19 14 9 4 0; do barra "$w" 0; sleep 0.04; done
EOF

# IMPORTANTE: login_cmd debe terminar con exec "$@" o la sesión no arranca
cat > "$LIB/ly-salida" <<EOF
#!/bin/sh
timeout --foreground 4 $LIB/ly-barra >/dev/null 2>&1
exec "\$@"
EOF
chmod 755 "$LIB/ly-barra" "$LIB/ly-salida"

# ---------- 3. Configurar ly ----------
[[ -f $RESPALDO ]] || cp "$LY" "$RESPALDO"
poner animation dur_file
poner dur_file_path "$DUR"
poner dur_offset_alignment bottomcenter
poner dur_x_offset 0
poner dur_y_offset -3
poner animation_frame_delay 15
poner animation_timeout_sec 5
poner full_color true
poner login_cmd "$LIB/ly-salida"

echo "Listo. Cierra sesión o reinicia para verlo."
