#!/bin/bash
set -e

# Restaurar cursor si se interrumpe
trap 'tput cnorm 2>/dev/null || true' EXIT INT TERM

mm() { awk -v px="$1" 'BEGIN { printf "%.1f", px * 25.4 / 300 }'; }

# ===== Función de menú con flechas =====
choose_option() {
  local prompt="$1"
  shift
  local options=("$@")
  local count=${#options[@]}
  local cur=0
  local key

  tput civis 2>/dev/null || true
  echo ""
  echo "$prompt"
  
  while true; do
    for ((i=0; i<count; i++)); do
      if [ "$i" -eq "$cur" ]; then
        printf "\033[36m ❯ %s\033[0m\n" "${options[$i]}"  # Cian
      else
        printf "   %s\n" "${options[$i]}"
      fi
    done
    
    read -rsn1 key
    
    if [[ $key == $'\x1b' ]]; then
      read -rsn2 key
      if [[ $key == "[A" ]]; then
        [ $cur -gt 0 ] && cur=$((cur - 1))
      elif [[ $key == "[B" ]]; then
        [ $cur -lt $((count - 1)) ] && cur=$((cur + 1))
      fi
    elif [[ -z "$key" ]]; then
      break  # Enter
    fi
    
    tput cuu "$count"
  done
  
  tput cnorm 2>/dev/null || true
  echo ""
  SELECTED="${options[$cur]}"
}

# ===== Defaults =====
DIR_DEFAULT="stickers"
OUT_DEFAULT="plancha"
LAYOUT_MODE_DEFAULT="repeat"
COLS_DEFAULT=4
CELL_W_DEFAULT=580
CELL_H_DEFAULT=580
PADDING_DEFAULT=20
ROW_PADDING_DEFAULT=20
MARGIN_DEFAULT=30
ORIENTATION_DEFAULT="portrait"
SIZE_MODE_DEFAULT="auto"
FILL_MODE_DEFAULT="last"
KEEP_GIF_FRAMES=0

echo ""
echo "=== Plancha de stickers ==="
echo ""

read -p "Carpeta de entrada [$DIR_DEFAULT]: " DIR; DIR=${DIR:-$DIR_DEFAULT}
if [ ! -d "$DIR" ]; then
  echo "ERROR: no existe la carpeta '$DIR'"
  exit 1
fi

read -p "Prefijo de salida (ej: plancha) [$OUT_DEFAULT]: " OUT_PREFIX; OUT_PREFIX=${OUT_PREFIX:-$OUT_DEFAULT}

# ===== Menús de flechas =====
choose_option "Disposición (defecto: $LAYOUT_MODE_DEFAULT):" \
  "repeat: 1 sticker repetido por fila" \
  "sequential: todos los stickers consecutivos"
LAYOUT_MODE="${SELECTED%%:*}"

read -p "Columnas por fila [$COLS_DEFAULT]: " COLS; COLS=${COLS:-$COLS_DEFAULT}
read -p "Padding horizontal (px) [$PADDING_DEFAULT]: " PADDING; PADDING=${PADDING:-$PADDING_DEFAULT}
read -p "Padding vertical (px) [$ROW_PADDING_DEFAULT]: " ROW_PADDING; ROW_PADDING=${ROW_PADDING:-$ROW_PADDING_DEFAULT}
read -p "Margen (px) [$MARGIN_DEFAULT]: " MARGIN; MARGIN=${MARGIN:-$MARGIN_DEFAULT}

choose_option "Orientación (defecto: $ORIENTATION_DEFAULT):" \
  "portrait: vertical" \
  "landscape: horizontal"
ORIENTATION="${SELECTED%%:*}"

choose_option "Tamaño de celda (defecto: $SIZE_MODE_DEFAULT):" \
  "auto: calcular para llenar el ancho" \
  "fixed: tamaño manual"
SIZE_MODE="${SELECTED%%:*}"

if [ "$SIZE_MODE" = "fixed" ]; then
  read -p "  Ancho de celda (px) [$CELL_W_DEFAULT]: " CELL_W; CELL_W=${CELL_W:-$CELL_W_DEFAULT}
  read -p "  Alto de celda (px) [$CELL_H_DEFAULT]: " CELL_H; CELL_H=${CELL_H:-$CELL_H_DEFAULT}
fi

choose_option "Rellenar última página (defecto: $FILL_MODE_DEFAULT):" \
  "last: repetir el último sticker" \
  "first: repetir el primer sticker" \
  "cycle: alternar stickers" \
  "none: dejar huecos vacíos"
FILL_MODE="${SELECTED%%:*}"

echo ""

COLS=$((COLS)); PADDING=$((PADDING)); ROW_PADDING=$((ROW_PADDING)); MARGIN=$((MARGIN))

# Validaciones
case "$LAYOUT_MODE" in repeat|sequential) ;; *) echo "ERROR: LAYOUT_MODE inválido"; exit 1 ;; esac
case "$ORIENTATION" in portrait|landscape) ;; *) echo "ERROR: ORIENTATION inválida"; exit 1 ;; esac
case "$SIZE_MODE" in auto|fixed) ;; *) echo "ERROR: SIZE_MODE inválido"; exit 1 ;; esac
case "$FILL_MODE" in last|first|cycle|none) ;; *) echo "ERROR: FILL_MODE inválido"; exit 1 ;; esac

for f in tile vstack pad scale loop crop overlay hstack; do
  if ! ffmpeg -hide_banner -filters 2>/dev/null | awk '{print $2}' | grep -qx "$f"; then
    echo "ERROR: falta el filtro '$f' en FFmpeg"
    exit 1
  fi
done

GIF_TMP=".gif_frames"
rm -rf "$GIF_TMP"; mkdir -p "$GIF_TMP"

FILES=()
GIF_N=0
while IFS= read -r f; do
  [ -z "$f" ] && continue
  case "$f" in
    *.[gG][iI][fF])
      GIF_N=$((GIF_N+1))
      OUT_GIF="$GIF_TMP/gif_$(printf '%03d' $GIF_N).png"
      WH=$(ffprobe -v error -select_streams v:0 \
            -show_entries stream=width,height -of csv=s=x:p=0 "$f" 2>/dev/null)
      if [ -z "$WH" ] || ! ffmpeg -y -loglevel error -i "$f" -frames:v 1 \
            -filter_complex "color=white:s=${WH}[bg];[0:v]format=rgba[fg];[bg][fg]overlay=format=auto,format=rgb24" \
            "$OUT_GIF"; then
        echo "AVISO: no pude extraer frame de '$f' (se omite)"
        continue
      fi
      FILES+=("$OUT_GIF")
      ;;
    *)
      FILES+=("$f")
      ;;
  esac
done < <(find "$DIR" -maxdepth 1 -type f \
  \( -iname '*.png' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.webp' -o -iname '*.gif' \) | sort)

N=${#FILES[@]}
if [ "$N" -lt 1 ]; then
  echo "ERROR: no encontré imágenes en '$DIR'"
  exit 1
fi

# ===== Geometría de página =====
if [ "$ORIENTATION" = "landscape" ]; then PAGE_W=3508; PAGE_H=2480
else PAGE_W=2480; PAGE_H=3508; fi
AVAIL_W=$((PAGE_W - 2*MARGIN))
AVAIL_H=$((PAGE_H - 2*MARGIN))

# ===== Tamaño de celda =====
if [ "$SIZE_MODE" = "auto" ]; then
  CELL_W=$(( (AVAIL_W - (COLS-1)*PADDING) / COLS ))
  CELL_H=$CELL_W
fi

# ===== Filas por página y paginación =====
RPP_MAX=$(( (AVAIL_H + ROW_PADDING) / (CELL_H + ROW_PADDING) ))
[ $RPP_MAX -lt 1 ] && RPP_MAX=1

if [ "$LAYOUT_MODE" = "repeat" ]; then
  ITEMS_POR_PAG_MAX=$RPP_MAX
  PAGES=$(( (N + ITEMS_POR_PAG_MAX - 1) / ITEMS_POR_PAG_MAX ))
  ITEMS_POR_PAG=$(( (N + PAGES - 1) / PAGES ))
  RPP=$ITEMS_POR_PAG
else
  ITEMS_POR_PAG_MAX=$(( COLS * RPP_MAX ))
  PAGES=$(( (N + ITEMS_POR_PAG_MAX - 1) / ITEMS_POR_PAG_MAX ))
  ITEMS_POR_PAG=$(( (N + PAGES - 1) / PAGES ))
  RPP=$(( (ITEMS_POR_PAG + COLS - 1) / COLS ))
fi
[ $RPP -gt $RPP_MAX ] && RPP=$RPP_MAX

# ===== Cuántas se van a repetir en la última página =====
if [ "$LAYOUT_MODE" = "repeat" ]; then
  LAST_COUNT=$(( N - (PAGES-1)*RPP ))
  if [ $LAST_COUNT -lt $RPP ] && [ "$FILL_MODE" != "none" ]; then
    REPEATS_LAST=$((RPP - LAST_COUNT))
    SUMMARY_LAST="$LAST_COUNT reales + $REPEATS_LAST repetidas"
  else
    SUMMARY_LAST="$LAST_COUNT reales (completa)"
  fi
else
  LAST_COUNT=$(( N - (PAGES-1)*ITEMS_POR_PAG ))
  LAST_ROWS=$(( (LAST_COUNT + COLS - 1) / COLS ))
  if [ $LAST_ROWS -lt $RPP ] && [ "$FILL_MODE" != "none" ]; then
    SUMMARY_LAST="$LAST_COUNT reales (rellena última fila)"
  else
    SUMMARY_LAST="$LAST_COUNT reales (completa)"
  fi
fi

# ===== Resumen =====
echo "=== Resumen ==="
echo "  Carpeta:            $DIR"
echo "  Salida:             ${OUT_PREFIX}.pdf"
echo "  Imágenes:           $N (incluye $GIF_N GIF)"
echo "  Disposición:        $LAYOUT_MODE"
echo "  Página:             $ORIENTATION A4 ($PAGE_W x $PAGE_H px)"
echo "  Margen:             $(mm $MARGIN) mm"
echo "  Celda:              ${CELL_W}x${CELL_H} px ($(mm $CELL_W) x $(mm $CELL_H) mm)"
echo "  Separación:         ${PADDING}px horiz / ${ROW_PADDING}px vert"
echo "  Filas por página:   $RPP (máx. físico: $RPP_MAX)"
echo "  Páginas:            $PAGES"
if [ "$LAYOUT_MODE" = "repeat" ]; then
  echo "  Stickers / página:  $((COLS * RPP)) ($RPP distintos)"
else
  echo "  Stickers / página:  $((COLS * RPP)) ($((COLS * RPP)) distintos)"
fi
echo "  Última página:      $SUMMARY_LAST"
echo ""

read -p "¿Proceder? (s/n) [s]: " OK
if [ "$OK" = "n" ]; then
  echo "Cancelado."
  exit 0
fi

# ===== Generar cada página =====
PAGE_FILES=()
for p in $(seq 0 $((PAGES-1))); do
  if [ "$LAYOUT_MODE" = "repeat" ]; then
    START=$((p * RPP))
    END=$((START + RPP - 1))
    [ $END -ge $N ] && END=$((N-1))
    COUNT=$((END - START + 1))
  else
    START=$((p * ITEMS_POR_PAG))
    END=$((START + ITEMS_POR_PAG - 1))
    [ $END -ge $N ] && END=$((N-1))
    COUNT=$((END - START + 1))
    ROWS_THIS_PAGE=$(( (COUNT + COLS - 1) / COLS ))
  fi

  INPUTS=()
  REPEATS=0
  FILTER=""

  if [ "$LAYOUT_MODE" = "repeat" ]; then
    for i in $(seq $START $END); do INPUTS+=(-i "${FILES[$i]}"); done
    if [ $p -eq $((PAGES-1)) ] && [ $COUNT -lt $RPP ] && [ "$FILL_MODE" != "none" ]; then
      FILL_COUNT=$((RPP - COUNT))
      case "$FILL_MODE" in
        last) for r in $(seq 1 $FILL_COUNT); do INPUTS+=(-i "${FILES[$END]}"); done ;;
        first) for r in $(seq 1 $FILL_COUNT); do INPUTS+=(-i "${FILES[$START]}"); done ;;
        cycle) for r in $(seq 0 $((FILL_COUNT-1))); do INPUTS+=(-i "${FILES[$((START + (r % COUNT)))]}"); done ;;
      esac
      REPEATS=$FILL_COUNT
      COUNT=$RPP
    fi
    for j in $(seq 0 $((COUNT-1))); do
      FILTER+="[$j:v]scale=${CELL_W}:${CELL_H}:force_original_aspect_ratio=decrease:flags=lanczos,"
      FILTER+="pad=${CELL_W}:${CELL_H}:(ow-iw)/2:(oh-ih)/2:color=white,"
      FILTER+="loop=loop=$((COLS-1)):size=1:start=0,"
      FILTER+="tile=${COLS}x1:padding=${PADDING}:margin=0:color=white,"
      FILTER+="pad=iw:ih+${ROW_PADDING}:0:0:color=white[r${j}];"
    done
    if [ "$COUNT" -eq 1 ]; then
      FILTER+="[r0]crop=iw:ih-${ROW_PADDING}:0:0,"
    else
      STACK=""
      for j in $(seq 0 $((COUNT-1))); do STACK+="[r${j}]"; done
      FILTER+="${STACK}vstack=inputs=${COUNT}:shortest=1,"
      FILTER+="crop=iw:ih-${ROW_PADDING}:0:0,"
    fi
  else
    for r in $(seq 0 $((ROWS_THIS_PAGE-1))); do
      ROW_STREAMS=""
      NUM_STREAMS=0
      for c in $(seq 0 $((COLS-1))); do
        slot=$((r * COLS + c))
        if [ $slot -lt "$COUNT" ]; then
          idx=$((START + slot))
        elif [ "$FILL_MODE" = "last" ]; then
          idx=$END
        elif [ "$FILL_MODE" = "first" ]; then
          idx=$START
        elif [ "$FILL_MODE" = "cycle" ]; then
          idx=$((START + (slot % COUNT)))
        else
          break
        fi

        INPUTS+=(-i "${FILES[$idx]}")
        in_idx=$(( ${#INPUTS[@]} / 2 - 1 ))
        FILTER+="[$in_idx:v]scale=${CELL_W}:${CELL_H}:force_original_aspect_ratio=decrease:flags=lanczos,"
        FILTER+="pad=${CELL_W}:${CELL_H}:(ow-iw)/2:(oh-ih)/2:color=white,"
        FILTER+="pad=${CELL_W}+${PADDING}:${CELL_H}:0:0:color=white[s${r}_${c}];"
        ROW_STREAMS+="[s${r}_${c}]"
        NUM_STREAMS=$((NUM_STREAMS+1))
      done

      if [ $NUM_STREAMS -eq 1 ]; then
        FILTER+="${ROW_STREAMS}pad=iw:ih+${ROW_PADDING}:0:0:color=white[r${r}];"
      elif [ $NUM_STREAMS -gt 1 ]; then
        FILTER+="${ROW_STREAMS}hstack=inputs=$NUM_STREAMS,"
        FILTER+="crop=iw-${PADDING}:ih:0:0,"
        FILTER+="pad=iw:ih+${ROW_PADDING}:0:0:color=white[r${r}];"
      fi
    done

    STACK=""
    for r in $(seq 0 $((ROWS_THIS_PAGE-1))); do STACK+="[r${r}]"; done
    if [ "$ROWS_THIS_PAGE" -eq 1 ]; then
      FILTER+="${STACK}crop=iw:ih-${ROW_PADDING}:0:0,"
    else
      FILTER+="${STACK}vstack=inputs=${ROWS_THIS_PAGE}:shortest=1,"
      FILTER+="crop=iw:ih-${ROW_PADDING}:0:0,"
    fi
  fi

  FILTER+="pad=iw+$((MARGIN*2)):ih+$((MARGIN*2)):${MARGIN}:${MARGIN}:color=white,"
  FILTER+="scale=${PAGE_W}:${PAGE_H}:force_original_aspect_ratio=decrease:flags=lanczos[img];"
  FILTER+="color=white:s=${PAGE_W}x${PAGE_H}[bg];"
  FILTER+="[bg][img]overlay=(W-w)/2:(H-h)/2,format=rgb24[out]"

  OUT_PAGE="${OUT_PREFIX}_$(printf '%02d' $((p+1))).png"
  echo "→ $OUT_PAGE  (página $((p+1)) de $PAGES)"
  ffmpeg -y -loglevel error "${INPUTS[@]}" \
    -filter_complex "$FILTER" -map "[out]" -frames:v 1 "$OUT_PAGE"
  PAGE_FILES+=("$OUT_PAGE")
done

# ===== PDF =====
if command -v img2pdf >/dev/null 2>&1; then
  echo "→ Generando PDF..."
  img2pdf --pagesize A4 --fit into --auto-orient "${PAGE_FILES[@]}" -o "${OUT_PREFIX}.pdf"
  echo "✅ ${OUT_PREFIX}.pdf  ($PAGES páginas)"
else
  echo "ℹ️  img2pdf no está instalado."
  echo "    En macOS: brew install img2pdf"
  echo "    En Linux: sudo apt install img2pdf (o pip install img2pdf)"
  echo "    Después: img2pdf --pagesize A4 --fit into --auto-orient ${PAGE_FILES[*]} -o ${OUT_PREFIX}.pdf"
fi

if [ "$KEEP_GIF_FRAMES" -eq 0 ]; then rm -rf "$GIF_TMP"; fi

echo "✅ Listo."