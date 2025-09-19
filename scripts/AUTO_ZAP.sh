#!/usr/bin/env bash
# scan_urls_with_zap.sh
# Legge url_list.txt (una URL per riga), risolve IP, crea cartelle e lancia scansioni ZAP.
# Configurazioni via variabili d'ambiente:
#   ZAP_PATH (default /usr/share/zaproxy/zap.sh)
#   URL_FILE (default url_list.txt)
#   ROOT_DIR (default full-dirs)

set -u
set -o pipefail
IFS=$'\n'

: "${ZAP_PATH:=/usr/share/zaproxy/zap.sh}"
: "${URL_FILE:=url_list.txt}"
: "${ROOT_DIR:=full-dirs}"

LOG_BAD="$ROOT_DIR/no_correct_domain.txt"
DATE_NAME=$(date +%Y%m%d)

if [ ! -x "$ZAP_PATH" ]; then
    echo "[-] ZAP non trovato o non eseguibile in: $ZAP_PATH"
    exit 2
fi

if [ ! -f "$URL_FILE" ]; then
    echo "[-] File $URL_FILE non trovato. Crea un file con una URL per riga."
    exit 3
fi

mkdir -p "$ROOT_DIR"
: > "$LOG_BAD"

sed -i 's/[[:space:]]\+$//' "$URL_FILE" || true

normalize_url() {
    local u=$1
    if [[ "$u" =~ ^https?:// ]]; then
        printf '%s' "$u"
    else
        printf 'http://%s' "$u"
    fi
}

get_host_from_url() {
    local u=$1
    local host
    host=$(echo "$u" | awk -F/ '{print $3}')
    printf '%s' "$host"
}

resolve_ip() {
    local hostport=$1
    local host="${hostport%%:*}"
    local ip

    if command -v getent >/dev/null 2>&1; then
        ip=$(getent ahosts "$host" 2>/dev/null | awk '{print $1}' | grep -Eo '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -n1 || true)
        [ -n "$ip" ] && { printf '%s' "$ip"; return 0; }
    fi

    if command -v dig >/dev/null 2>&1; then
        ip=$(dig +short A "$host" 2>/dev/null | grep -Eo '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -n1 || true)
        [ -n "$ip" ] && { printf '%s' "$ip"; return 0; }
    fi

    if command -v ping >/dev/null 2>&1; then
        ip=$(ping -c 1 -W 2 "$host" 2>/dev/null | grep -oP '\((\d{1,3}\.){3}\d{1,3}\)' | tr -d '()' | head -n1 || true)
        [ -n "$ip" ] && { printf '%s' "$ip"; return 0; }
    fi

    return 1
}

safe_name() {
    local s=$1
    echo "$s" | sed -E 's/[^A-Za-z0-9._-]/-/g' | sed -E 's/-+/-/g'
}

line_num=0
while IFS= read -r rawline || [ -n "$rawline" ]; do
    ((line_num++))
    line=$(echo "$rawline" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
    [ -z "$line" ] && continue
    case "$line" in
        \#*) continue;;
    esac

    url=$(normalize_url "$line")
    hostport=$(get_host_from_url "$url")
    host="${hostport%%:*}"

    http_code=$(curl -m 10 -k -s -o /dev/null -w "%{http_code}" "$url" || echo "000")
    if ! [[ "$http_code" =~ ^2[0-9]{2}$ || "$http_code" =~ ^3[0-9]{2}$ ]]; then
        echo "[-] Status code $http_code non valido per $url (linea $line_num)."
        echo "[-] Status code $http_code non valido per $url (linea $line_num)." >> "$LOG_BAD"
        continue
    fi

    ip_addr=$(resolve_ip "$hostport" || true)
    if [ -z "$ip_addr" ]; then
        echo "[-] Impossibile risolvere $host per $url (linea $line_num)."
        echo "[-] Impossibile risolvere $host per $url (linea $line_num)." >> "$LOG_BAD"
        continue
    fi

    echo "[*] $url -> $ip_addr"

    safe_host=$(safe_name "$host")
    dir_path="$ROOT_DIR/${safe_host}-${ip_addr}/$DATE_NAME"
    mkdir -p "$dir_path"
    absolute_path=$(realpath "$dir_path")

    base_fname="${safe_host}-${ip_addr}_${DATE_NAME}"
    html_out="$absolute_path/${base_fname}_ZAP.html"
    pdf_out="$absolute_path/${base_fname}_ZAP.pdf"

    echo "[*] Avvio ZAP per $url, output: $html_out"
    "$ZAP_PATH" -cmd -quickurl "$url" -quickout "$html_out" -silent -quickprogress 2>/dev/null || {
        echo "[-] ZAP ha fallito per $url (linea $line_num)."
        echo "[-] ZAP ha fallito per $url (linea $line_num)." >> "$LOG_BAD"
        continue
    }

    if [ -f "$html_out" ] && command -v weasyprint >/dev/null 2>&1; then
        weasyprint "$html_out" "$pdf_out" 2>/dev/null || echo "[-] weasyprint ha fallito per $html_out"
        rm -f "$html_out"
    elif [ -f "$html_out" ]; then
        echo "[!] weasyprint non installato — conservato HTML in $html_out"
    else
        echo "[-] Nessun report HTML generato per $url"
    fi

    echo "[+] Fatto per $url"
done < "$URL_FILE"

echo "[*] Scansione completata. Vedi $LOG_BAD per URL non corretti."
exit 0
