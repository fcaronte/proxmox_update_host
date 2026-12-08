#!/bin/bash

# ======================================================================
# SCRIPT: update-proxmox.sh
# VERSIONE: 2.0.2 (aggiornamento host Proxmox: controllo errori, non
#                  interattivo, background, controllo spazio, kernel per
#                  serie con supporto al pin, notifiche Home Assistant)
# ======================================================================

# --- USER CONFIG ---
LOG_FILE="/root/pve_update.log"
KERNEL_SERIES=""                     # vuoto = serie del kernel in uso (es. 6.8). Oppure forzala: "6.8"
MIN_FREE_MB=2048                     # MB liberi minimi su / per aggiornare
BOOT_MIN_FREE_MB=200                 # MB liberi minimi su /boot e /boot/efi (se sono partizioni separate)
DISK_WARN_PCT=85                     # avviso oltre questa % di utilizzo
LOCK_TIMEOUT=600                     # secondi di attesa se apt è già in uso (es. aggiornamento dalla GUI)

# Home Assistant (usa /root/ha_secret.conf, come gli altri script)
HA_PUSH_MAX=350                      # caratteri massimi della notifica push
HA_PERSISTENT=true                   # report completo nelle notifiche persistenti di HA
HA_CLICK_URL=""                      # opzionale: pagina HA aperta toccando la notifica
# -------------------

SCRIPT_VERSION="2.0.2"
SCRIPT_PATH="$(readlink -f "$0")"
HOST_NAME=$(hostname -s)
HOST_IP=$(hostname -I | awk '{print $1}')

HA_MODE=false
BG_MODE=false
CHECK_ONLY=false
declare -a REPORT        # righe del report (in ordine)
declare -a CHILD_ARGS    # argomenti da passare al processo in background
N_ERR=0
N_WARN=0
REBOOT_NEEDED=false
FULL_PKG_LIST=""

# --- HELP ---
show_help() {
    echo "Utilizzo: $0 [opzioni]"
    echo ""
    echo "Opzioni:"
    echo "  bg, --bg       Esegui staccato dalla sessione (consigliato da SSH/VPN) e mostra il log"
    echo "  ha, --ha       Notifiche Home Assistant (/root/ha_secret.conf)"
    echo "  check, --check Solo controllo: aggiornamenti disponibili e stato del kernel, nessuna installazione."
    echo "                 Con 'ha' notifica solo se c'è qualcosa da fare: adatto a cron."
    echo ""
    echo "Esempi:"
    echo "  $0 bg ha                 aggiornamento completo in background con notifica"
    echo "  $0 check ha              (cron) avvisa se ci sono aggiornamenti o un riavvio da fare"
    exit 0
}

for ARG in "$@"; do
    case "$ARG" in
        ha|--ha)                HA_MODE=true; CHILD_ARGS+=("ha") ;;
        bg|--bg|background)     BG_MODE=true ;;
        check|--check)          CHECK_ONLY=true; CHILD_ARGS+=("check") ;;
        -h|--help)              show_help ;;
        *)                      echo "Opzione sconosciuta: $ARG"; show_help ;;
    esac
done

if [ "$(id -u)" -ne 0 ]; then
    echo "Errore: lo script va eseguito come root."
    exit 1
fi

# ======================================================================
# MODALITÀ BACKGROUND: rilancia se stesso staccato dalla sessione.
# Se SSH o la VPN cadono, apt/dpkg non vengono interrotti a metà.
# ======================================================================
if [ "$BG_MODE" = true ]; then
    touch "$LOG_FILE"
    START_LINE=$(( $(wc -l < "$LOG_FILE") + 1 ))
    setsid bash -c '
        L="$1"; S="$2"; shift 2
        PVE_UPD_CHILD=1 bash "$S" "$@" >> "$L" 2>&1
        echo "🏁 Processo terminato alle $(date)" >> "$L"
    ' _ "$LOG_FILE" "$SCRIPT_PATH" "${CHILD_ARGS[@]}" </dev/null >/dev/null 2>&1 &
    disown

    echo "🚀 Aggiornamento avviato in background."
    echo "⚠️  Continuerà anche se la connessione SSH/Tailscale cade."
    echo "📋 Log: $LOG_FILE (Ctrl+C per uscire dal log senza fermare l'aggiornamento)"
    echo "--------------------------------------------------------"
    sleep 1
    tail -n +"$START_LINE" -f "$LOG_FILE"
    exit 0
fi

# In primo piano: output anche nel file di log
[ -z "$PVE_UPD_CHILD" ] && exec > >(tee -a "$LOG_FILE") 2>&1

# ======================================================================
# FUNZIONI
# ======================================================================

fmt_mb() {
    awk -v m="$1" 'BEGIN { if (m >= 1024) printf "%.1f GB", m/1024; else printf "%d MB", m }'
}

add() {   # add "<riga>" : aggiunge una riga al report e aggiorna i contatori
    REPORT+=("$1")
    [[ "$1" == "❌"* ]] && ((N_ERR++))
    [[ "$1" == "⚠️"* || "$1" == "🟠"* ]] && ((N_WARN++))
}

setup_ha() {
    [ "$HA_MODE" = true ] || return 0
    [ -f "/root/ha_secret.conf" ] && source /root/ha_secret.conf
    HA_BASE_URL="${HA_BASE_URL:-${HA_URL%%/api/*}}"
    if [ -z "$HA_URL" ] || [ -z "$HA_TOKEN" ]; then
        echo "Attenzione: HA_URL/HA_TOKEN mancanti in /root/ha_secret.conf, notifiche disattivate."
        HA_MODE=false
    fi
}

ha_post() {
    curl -k -s -X POST -H "Authorization: $HA_TOKEN" -H "Content-Type: application/json" \
         -d "$2" "$1" > /dev/null
}

invia_ha() {
    local PAYLOAD
    PAYLOAD=$(python3 -c '
import json, sys
title, msg, tag, url = sys.argv[1:5]
data = {"tag": tag}
if url:
    data["url"] = url
    data["clickAction"] = url
print(json.dumps({"title": title, "message": msg, "data": data}))
' "$1" "$2" "$3" "$HA_CLICK_URL")
    ha_post "$HA_URL" "$PAYLOAD"
}

invia_ha_persistente() {
    [ "$HA_PERSISTENT" = true ] && [ -n "$HA_BASE_URL" ] || return 0
    local PAYLOAD
    PAYLOAD=$(python3 -c '
import json, sys
title, msg, nid = sys.argv[1:4]
print(json.dumps({"title": title, "message": msg.replace("\n", "  \n"), "notification_id": nid}))
' "$1" "$2" "$3")
    ha_post "$HA_BASE_URL/api/services/persistent_notification/create" "$PAYLOAD"
}

componi_push() {
    local FOOTER=""
    [ "$HA_PERSISTENT" = true ] && FOOTER="Report completo nelle notifiche di HA."
    python3 -c '
import sys
summary, maxlen, footer = sys.argv[1], int(sys.argv[2]), sys.argv[3]
lines = [l for l in sys.stdin.read().splitlines() if l.strip()]
budget = maxlen - len(footer) - 30
out, used, shown = [summary], len(summary), 0
for l in lines:
    if used + 1 + len(l) > budget:
        break
    out.append(l); used += 1 + len(l); shown += 1
omitted = len(lines) - shown
if omitted:
    out.append(("... altre %d righe. %s" % (omitted, footer)).strip())
print("\n".join(out))
' "$1" "$HA_PUSH_MAX" "$FOOTER"
}

# Controlla lo spazio su /, /boot e /boot/efi (questi ultimi solo se sono partizioni separate)
controlla_spazio() {
    local MNT PCT FREE MIN BLOCCA=0
    for MNT in / /boot /boot/efi; do
        [ "$MNT" = "/" ] || mountpoint -q "$MNT" || continue
        read -r PCT FREE < <(df -P "$MNT" | awk 'NR==2 {gsub("%","",$5); print $5, int($4/1024)}')
        [[ "$PCT" =~ ^[0-9]+$ && "$FREE" =~ ^[0-9]+$ ]] || continue
        MIN=$BOOT_MIN_FREE_MB; [ "$MNT" = "/" ] && MIN=$MIN_FREE_MB
        echo "   $MNT: ${PCT}% usato, $(fmt_mb "$FREE") liberi"
        if [ "$FREE" -lt "$MIN" ]; then
            add "❌ Spazio insufficiente su $MNT: $(fmt_mb "$FREE") liberi (minimo $(fmt_mb "$MIN"))"
            BLOCCA=1
        elif [ "$PCT" -ge "$DISK_WARN_PCT" ]; then
            add "🟠 $MNT al ${PCT}% ($(fmt_mb "$FREE") liberi)"
        fi
    done
    return $BLOCCA
}

# Ritorna 0 se la versione $1 è più recente di $2
piu_recente() {
    [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" = "$1" ]
}

# Kernel che partirà al prossimo riavvio. Stampa la versione oppure niente se non determinabile.
#  1) pin ufficiale di proxmox-boot-tool
#  2) GRUB con GRUB_DEFAULT=0: il kernel della PRIMA voce del menu (anche voci personalizzate)
#  3) systemd-boot gestito da proxmox-boot-tool: il kernel più recente
kernel_prossimo_avvio() {
    local PINNED="$1" NEWEST="$2" CFG=/boot/grub/grub.cfg DEF V
    if [ -n "$PINNED" ]; then echo "$PINNED"; return; fi

    if [ -f "$CFG" ] && ! proxmox-boot-tool status 2>/dev/null | grep -q "configured with: uefi"; then
        DEF=$(grep -E '^GRUB_DEFAULT=' /etc/default/grub 2>/dev/null | tail -n 1 | cut -d= -f2- | tr -d "\"'")
        [ "${DEF:-0}" = "0" ] || return
        grub-editenv list 2>/dev/null | grep -qE '^(saved_entry|next_entry)=.' && return
        V=$(awk '/^(menuentry|submenu) /{n++} n==1 && /^[[:space:]]*linux[[:space:]]/ {
                 if (match($0, /vmlinuz-[^ ]+/)) { print substr($0, RSTART+8, RLENGTH-8); exit } }' "$CFG")
        echo "$V"
        return
    fi

    proxmox-boot-tool status 2>/dev/null | grep -q "configured with: uefi" && echo "$NEWEST"
}

# Kernel: confronta solo con la serie in uso (es. 6.8.x) e controlla quale kernel partirà al riavvio
controlla_kernel() {
    local RUNNING SERIES ALL LATEST NEWEST_ANY PINNED BOOT_NEXT
    RUNNING=$(uname -r)
    SERIES=${KERNEL_SERIES:-$(echo "$RUNNING" | cut -d. -f1,2)}
    ALL=$(ls /boot/vmlinuz-*-pve 2>/dev/null | sed 's#.*/vmlinuz-##' | sort -V)

    echo ""
    echo "=== Kernel ==="
    echo "In uso: $RUNNING (serie $SERIES)"

    if [ -z "$ALL" ]; then
        add "⚠️ Nessun kernel -pve trovato in /boot"
        return
    fi

    LATEST=$(echo "$ALL" | grep "^${SERIES//./\\.}\." | tail -n 1)
    NEWEST_ANY=$(echo "$ALL" | tail -n 1)
    if command -v proxmox-boot-tool &>/dev/null; then
        PINNED=$(proxmox-boot-tool kernel list 2>/dev/null | awk '/^Pinned kernel:/ {getline; print $1}')
    fi
    BOOT_NEXT=$(kernel_prossimo_avvio "$PINNED" "$NEWEST_ANY")

    echo "Ultimo della serie $SERIES: ${LATEST:-nessuno}"
    [ -n "$PINNED" ] && echo "Kernel fissato (pin): $PINNED"
    echo "Al prossimo riavvio: ${BOOT_NEXT:-non determinabile}"

    if [ -z "$LATEST" ]; then
        add "⚠️ Nessun kernel della serie $SERIES installato"
        return
    fi

    if piu_recente "$LATEST" "$RUNNING"; then
        if [ -z "$BOOT_NEXT" ] || [ "$BOOT_NEXT" = "$LATEST" ]; then
            REBOOT_NEEDED=true
            add "🔁 Riavvio richiesto: kernel $RUNNING → $LATEST"
        elif [ -n "$PINNED" ]; then
            add "⚠️ Disponibile il kernel $LATEST, ma il pin punta a $PINNED: aggiorna il pin prima di riavviare (proxmox-boot-tool kernel pin $LATEST)"
        else
            add "⚠️ Disponibile il kernel $LATEST, ma al riavvio partirebbe $BOOT_NEXT: controlla il menu di avvio"
        fi
    else
        add "✅ Kernel allineato: $RUNNING (ultimo della serie $SERIES)"
        # Riavviando partirebbe un kernel di un'altra serie?
        if [ -n "$BOOT_NEXT" ] && [ "$BOOT_NEXT" != "$RUNNING" ] && [ "$(echo "$BOOT_NEXT" | cut -d. -f1,2)" != "$SERIES" ]; then
            add "⚠️ Al prossimo riavvio partirebbe $BOOT_NEXT invece della serie $SERIES: controlla pin o menu di avvio"
        fi
    fi

    if [ "$(echo "$NEWEST_ANY" | cut -d. -f1,2)" != "$SERIES" ] && piu_recente "$NEWEST_ANY" "$LATEST"; then
        echo "Installato anche $NEWEST_ANY (serie diversa, ignorato nel controllo)."
    fi
}

# Report finale (console + Home Assistant) e uscita
fine() {
    local RC=${1:-0} E FULL=""
    for E in "${REPORT[@]}"; do FULL+="$E"$'\n'; done
    [ -n "$FULL_PKG_LIST" ] && FULL+="📦 Pacchetti: $FULL_PKG_LIST"$'\n'

    echo ""
    echo "=== REPORT FINALE ($HOST_NAME - $HOST_IP) ==="
    echo -n "$FULL"
    echo "--- Procedura terminata: $(date) ---"

    if [ "$HA_MODE" = true ]; then
        # In modalità check notifica solo se c'è qualcosa da fare
        if [ "$CHECK_ONLY" = true ] && [ "${N_UPD:-0}" -eq 0 ] && [ "$REBOOT_NEEDED" = false ] \
           && [ "$N_ERR" -eq 0 ] && [ "$N_WARN" -eq 0 ]; then
            exit "$RC"
        fi

        local TITLE="Proxmox Update - $HOST_NAME"
        [ "$CHECK_ONLY" = true ] && TITLE="Proxmox Check - $HOST_NAME"
        if [ "$N_ERR" -gt 0 ] || [ "$N_WARN" -gt 0 ]; then
            TITLE="⚠️ $TITLE"
        elif [ "$REBOOT_NEEDED" = true ]; then
            TITLE="🔁 $TITLE"
        fi

        local SUMMARY="🖥️ $HOST_NAME:"
        if [ "$CHECK_ONLY" = true ]; then
            SUMMARY+=" ${N_UPD:-0} aggiornamenti disponibili"
        else
            SUMMARY+=" ${N_UPD:-0} pacchetti aggiornati"
        fi
        [ "$REBOOT_NEEDED" = true ] && SUMMARY+=" | riavvio richiesto"
        [ "$N_ERR" -gt 0 ] && SUMMARY+=" | $N_ERR errori"

        local PUSH
        PUSH=$( {
            for E in "${REPORT[@]}"; do [[ "$E" == "❌"* ]] && echo "$E"; done
            for E in "${REPORT[@]}"; do [[ "$E" == "🔁"* || "$E" == "⚠️"* || "$E" == "🟠"* ]] && echo "$E"; done
            for E in "${REPORT[@]}"; do [[ "$E" != "❌"* && "$E" != "🔁"* && "$E" != "⚠️"* && "$E" != "🟠"* ]] && echo "$E"; done
        } | componi_push "$SUMMARY" )

        invia_ha "$TITLE" "$PUSH" "pve_update_${HOST_NAME}"
        invia_ha_persistente "$TITLE" "🖥️ Server: $HOST_NAME ($HOST_IP)"$'\n'"$FULL" "pve_update_${HOST_NAME}"
        echo "Notifica Home Assistant inviata."
    fi
    exit "$RC"
}

# Esegue un comando apt mostrando l'output e salvandolo in $APT_OUT. Ritorna il codice di uscita.
esegui() {
    local TMP RC
    TMP=$(mktemp)
    "$@" 2>&1 | tee "$TMP"
    RC=${PIPESTATUS[0]}
    APT_OUT=$(cat "$TMP")
    rm -f "$TMP"
    return $RC
}

# Ultime righe di errore utili di apt
motivo_apt() {
    local M
    M=$(echo "$APT_OUT" | grep -E '^(E|Err):' | head -n 2 | cut -c1-150 | paste -sd ' ' -)
    echo "$APT_OUT" | grep -qi "no space left on device" && M="spazio disco esaurito"
    echo "${M:-vedi $LOG_FILE}"
}

# ======================================================================
# ESECUZIONE
# ======================================================================
echo ""
echo "--- Aggiornamento Proxmox v$SCRIPT_VERSION su $HOST_NAME ($HOST_IP): $(date) ---"
[ "$CHECK_ONLY" = true ] && echo "*** SOLO CONTROLLO: nessun pacchetto verrà installato ***"
setup_ha

export DEBIAN_FRONTEND=noninteractive
APT_OPTS=(-o DPkg::Lock::Timeout="$LOCK_TIMEOUT")
DPKG_OPTS=(-o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

PVE_BEFORE=$(pveversion 2>/dev/null | awk -F/ '{print $2}')

# 1. Sincronizza i repository
echo ""
echo "=== 1. apt-get update ==="
if ! esegui apt-get "${APT_OPTS[@]}" update; then
    # Errori dovuti solo al repository enterprise senza abbonamento (401): avviso e proseguo
    ERR_LINES=$(echo "$APT_OUT" | grep -E '^(E|Err):')
    OTHER_ERR=$(echo "$ERR_LINES" | grep -vi 'enterprise.proxmox.com' | grep -v 'Some index files failed to download')
    if [ -z "$OTHER_ERR" ] && echo "$ERR_LINES" | grep -qi 'enterprise.proxmox.com'; then
        add "⚠️ Repository enterprise attivo senza abbonamento: ignorato. Disattivalo in Nodo > Aggiornamenti > Repository"
    else
        add "❌ apt-get update fallito: $(motivo_apt)"
        fine 1
    fi
fi
N_REPO_WARN=$(echo "$APT_OUT" | grep -c '^W:')
[ "$N_REPO_WARN" -gt 0 ] && echo "($N_REPO_WARN avvisi dai repository, vedi sopra)"

# Pacchetti che verrebbero aggiornati/installati (simulazione)
PKGS=$(apt-get -s "${APT_OPTS[@]}" dist-upgrade 2>/dev/null | awk '/^Inst / {print $2}')
N_UPD=$(echo "$PKGS" | grep -c .)
echo ""
echo "Aggiornamenti disponibili: $N_UPD"
[ "$N_UPD" -gt 0 ] && FULL_PKG_LIST=$(echo "$PKGS" | paste -sd ',' - | sed 's/,/, /g')

# Solo controllo
if [ "$CHECK_ONLY" = true ]; then
    if [ "$N_UPD" -gt 0 ]; then
        add "📦 $N_UPD aggiornamenti disponibili"
    else
        add "🟡 Nessun aggiornamento disponibile"
    fi
    controlla_kernel
    fine 0
fi

if [ "$N_UPD" -eq 0 ]; then
    add "🟡 Nessun aggiornamento disponibile"
else
    # 2. Spazio disco
    echo ""
    echo "=== 2. Controllo spazio ==="
    if ! controlla_spazio; then
        add "❌ Aggiornamento annullato per spazio insufficiente"
        controlla_kernel
        fine 1
    fi

    # 3. Aggiornamento (stile GUI Proxmox), non interattivo: mantiene le tue configurazioni
    echo ""
    echo "=== 3. apt-get dist-upgrade ==="
    if ! esegui apt-get "${APT_OPTS[@]}" "${DPKG_OPTS[@]}" -y dist-upgrade; then
        add "❌ dist-upgrade fallito: $(motivo_apt). Controlla con: dpkg --configure -a"
        controlla_kernel
        fine 1
    fi
    add "✅ $N_UPD pacchetti aggiornati"

    PVE_AFTER=$(pveversion 2>/dev/null | awk -F/ '{print $2}')
    if [ -n "$PVE_BEFORE" ] && [ "$PVE_BEFORE" != "$PVE_AFTER" ]; then
        add "✅ Proxmox VE $PVE_BEFORE → $PVE_AFTER"
    fi

    # Microcode della CPU: attivo solo dopo un riavvio
    if echo "$PKGS" | grep -qE '^(intel|amd64)-microcode$'; then
        REBOOT_NEEDED=true
        add "🔁 Riavvio consigliato: microcode della CPU aggiornato"
    fi
fi

# 4. Pulizia: pacchetti orfani, vecchi kernel non più necessari e cache obsoleta
echo ""
echo "=== 4. Pulizia ==="
esegui apt-get "${APT_OPTS[@]}" -y autoremove --purge || add "⚠️ autoremove non riuscito: $(motivo_apt)"
esegui apt-get "${APT_OPTS[@]}" autoclean || add "⚠️ autoclean non riuscito"

# 5. Riavvio richiesto?
if [ -f /var/run/reboot-required ] && [ "$REBOOT_NEEDED" = false ]; then
    REBOOT_NEEDED=true
    add "🔁 Riavvio richiesto dal sistema (/var/run/reboot-required)"
fi
controlla_kernel

fine 0
