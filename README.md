---
🌍 Language / Lingua

- [🇮🇹 Leggi in Italiano](#-proxmox-host-updater-italiano)
- [🇬🇧 Read in English](#-proxmox-host-updater-english)

---

# 🇮🇹 Proxmox Host Updater (Italiano)

## 🚀 Proxmox Host Updater (v2.0.2)

[![Bash Script](https://img.shields.io/badge/language-Bash-4EAA25.svg)](https://www.gnu.org/software/bash/)
[![Proxmox](https://img.shields.io/badge/Platform-Proxmox-E57020.svg)](https://www.proxmox.com)

Script Bash per aggiornare in sicurezza il sistema operativo dell'host Proxmox VE: sincronizza i repository, esegue il `dist-upgrade`, pulisce i file obsoleti e verifica se serve un riavvio. La versione 2.0.0 aggiunge il **controllo degli errori**, l'**esecuzione staccata dalla sessione** (sicura via SSH/Tailscale), il **controllo dello spazio**, un **controllo del kernel per serie** che rispetta il kernel fissato (pin) e le **notifiche Home Assistant**.

---

## 🌟 Novità Versione 2.0.0

- **Si ferma al primo errore:** se `apt-get update` o `dist-upgrade` falliscono (es. rete assente, repository irraggiungibile, disco pieno), lo script si ferma e riporta il motivo invece di proseguire.
- **Proxmox senza abbonamento (2.0.1):** se gli unici errori vengono dal repository enterprise (401), lo script li segnala con ⚠️ e prosegue con gli altri repository.
- **Non interattivo:** nessuna domanda sui file di configurazione durante l'aggiornamento; le tue configurazioni vengono mantenute (`--force-confold`). Ideale per cron.
- **Esecuzione in background (`bg`):** lo script si rilancia staccato dalla sessione con `setsid`. Se SSH o la VPN cadono, `apt`/`dpkg` non vengono interrotti a metà.
- **Controllo spazio:** prima dell'aggiornamento verifica `/` (minimo 2 GB liberi) e, se sono partizioni separate, `/boot` e `/boot/efi`.
- **Kernel per serie:** il controllo del riavvio considera solo la serie del kernel in uso (es. `6.8.x`). Un kernel di una serie più nuova installato (es. `7.x`) non fa più scattare l'avviso. Tiene conto del kernel fissato con `proxmox-boot-tool kernel pin`.
- **Attesa del lock di apt:** se un aggiornamento è già in corso (es. dalla GUI di Proxmox), attende fino a 10 minuti invece di fallire.
- **Report completo:** numero ed elenco dei pacchetti aggiornati, versione di Proxmox VE prima e dopo (es. `8.4.1 → 8.4.5`), avviso se è stato aggiornato il microcode della CPU.
- **Modalità `check`:** solo controllo di aggiornamenti disponibili e stato del kernel, senza installare nulla.
- **Notifiche Home Assistant (`ha`):** riepilogo breve sul telefono e report completo nelle notifiche persistenti di HA, con il nome del server nel titolo.
- **Log su file:** tutto l'output viene salvato in `/root/pve_update.log`.

---

## 🛠️ Prerequisiti

- **Host:** Proxmox VE, eseguito come `root`.
- **Pacchetti:** `curl` e `python3` per le notifiche Home Assistant (presenti di default su Proxmox VE).

## 📥 Installazione

```bash
wget -qO /root/update-proxmox.sh https://github.com/fcaronte/proxmox_update_host/raw/refs/heads/main/update-proxmox.sh
chmod +x /root/update-proxmox.sh
```

La modalità `bg` richiede che lo script sia salvato come file (come sopra), perché si rilancia da solo.

---

## 🚀 Utilizzo

| Comando | Descrizione |
| --- | --- |
| `update-proxmox.sh` | Aggiornamento completo in primo piano. |
| `update-proxmox.sh bg` | Aggiornamento completo staccato dalla sessione, con il log in diretta (**consigliato** via SSH/VPN). `Ctrl+C` chiude il log senza fermare l'aggiornamento. |
| `update-proxmox.sh bg ha` | Come sopra, con notifica a Home Assistant. |
| `update-proxmox.sh check` | Solo controllo: aggiornamenti disponibili e stato del kernel, nessuna installazione. |
| `update-proxmox.sh check ha` | Controllo con notifica **solo se c'è qualcosa da fare**. Adatto a cron. |

---

## 🧠 Controllo del kernel

Lo script individua la serie del kernel in uso (es. `6.8` da `6.8.12-11-pve`) e confronta solo i kernel di quella serie installati in `/boot`. Considera anche quale kernel partirà davvero al prossimo riavvio:

1. il kernel fissato con `proxmox-boot-tool kernel pin`, se presente;
2. con GRUB e `GRUB_DEFAULT=0`, il kernel della **prima voce del menu**, comprese le voci personalizzate (es. una voce `Kernel 6.8 + VFIO Passthrough` in `/etc/grub.d/`);
3. con systemd-boot, il kernel più recente installato.

Se non è possibile determinarlo (es. `GRUB_DEFAULT=saved`), lo script non dà avvisi sul prossimo avvio.

Esempio con installati `6.8.12-11`, `6.8.12-13` e `7.0.2`:

| Kernel in uso | Pin | Risultato |
| --- | --- | --- |
| 6.8.12-11 | 6.8.12-13 | 🔁 Riavvio richiesto: 6.8.12-11 → 6.8.12-13 |
| 6.8.12-11 | 6.8.12-11 | ⚠️ Disponibile 6.8.12-13 ma il pin punta al vecchio: aggiorna il pin prima di riavviare |
| 6.8.12-13 | 6.8.12-13 | ✅ Kernel allineato |
| 6.8.12-13 | nessuno, prima voce GRUB = 6.8.12-13 | ✅ Kernel allineato |
| 6.8.12-13 | nessuno, prima voce GRUB = 7.0.2 | ✅ Allineato, ma ⚠️ al prossimo riavvio partirebbe il 7.0.2 |

Per controllare sempre una serie precisa invece di quella in uso, imposta `KERNEL_SERIES="6.8"`.

Lo script segnala anche un riavvio consigliato se è stato aggiornato il microcode della CPU (`intel-microcode` / `amd64-microcode`) o se esiste `/var/run/reboot-required`.

---

## ⚙️ Configurazione

Le impostazioni si trovano nella sezione `USER CONFIG` in cima allo script:

| Variabile | Default | Descrizione |
| --- | --- | --- |
| `LOG_FILE` | `/root/pve_update.log` | File di log. |
| `KERNEL_SERIES` | *(vuoto)* | Serie del kernel da controllare. Vuoto = serie in uso. |
| `MIN_FREE_MB` | `2048` | MB liberi minimi su `/` per aggiornare. |
| `BOOT_MIN_FREE_MB` | `200` | MB liberi minimi su `/boot` e `/boot/efi` (se separati). |
| `DISK_WARN_PCT` | `85` | Avviso oltre questa % di utilizzo. |
| `LOCK_TIMEOUT` | `600` | Secondi di attesa se apt è già in uso. |
| `HA_PUSH_MAX` | `350` | Caratteri massimi della notifica push. |
| `HA_PERSISTENT` | `true` | Report completo nelle notifiche persistenti di HA. |
| `HA_CLICK_URL` | *(vuoto)* | Pagina di HA aperta toccando la notifica (es. `/lovelace/0`). |

---

## 🔑 Integrazione Home Assistant

Lo script usa lo stesso file degli altri script (`update-lxc.sh`, `update-os-lxc.sh`). Crea `/root/ha_secret.conf`:

```bash
HA_URL="https://tuo-ha.duckdns.org/api/services/notify/mobile_app_tuo_smartphone"
HA_TOKEN="Bearer TUO_TOKEN_LONG_LIVED"
```

Il token deve appartenere a un utente amministratore per creare le notifiche persistenti. Il titolo della notifica è `Proxmox Update - <server>` (oppure `Proxmox Check - <server>`), con 🔁 se serve un riavvio e ⚠️ in caso di errori o avvisi.

Esempio di notifica completa:

```text
🔁 Proxmox Update - pve1

🖥️ Server: pve1 (192.168.1.10)
✅ 23 pacchetti aggiornati
✅ Proxmox VE 8.4.1 → 8.4.5
🔁 Riavvio richiesto: kernel 6.8.12-11-pve → 6.8.12-13-pve
📦 Pacchetti: proxmox-kernel-6.8.12-13-pve-signed, pve-manager, qemu-server, ...
```

---

## 📋 Cosa fa esattamente lo script?

1. **`apt-get update`**: aggiorna l'elenco dei pacchetti. In caso di errore si ferma (gli errori del solo repository enterprise sono un avviso).
2. **Controllo spazio** su `/`, `/boot` e `/boot/efi` (solo se ci sono aggiornamenti da installare).
3. **`apt-get dist-upgrade`**: aggiorna il sistema gestendo le dipendenze (raccomandato per Proxmox), in modo non interattivo.
4. **`apt-get autoremove --purge`** e **`apt-get autoclean`**: rimuovono pacchetti orfani, vecchi kernel non più necessari e cache obsoleta.
5. **Controllo riavvio**: kernel per serie (con pin), microcode della CPU e `/var/run/reboot-required`.

## ⏰ Esecuzione automatica (cron)

Il log viene già scritto in `/root/pve_update.log`, non serve redirezionare l'output. Apri il crontab con `crontab -e` e aggiungi, per esempio:

```bash
# Ogni giorno alle 08:00: avvisa solo se ci sono aggiornamenti o un riavvio da fare
0 8 * * * /root/update-proxmox.sh check ha

# Ogni lunedì alle 03:00: aggiornamento completo con notifica
0 3 * * 1 /root/update-proxmox.sh ha
```

## ⚠️ Avvertenze

- **Riavvio:** lo script segnala quando serve un riavvio ma **non riavvia mai l'host** automaticamente. Pianifica tu il riavvio, quando container e VM possono fermarsi.
- **Configurazioni:** con `--force-confold` vengono mantenute le tue configurazioni modificate; le nuove versioni proposte dai pacchetti vengono salvate come file `.dpkg-dist`.
- **Kernel fissato:** se usi il pin, aggiornalo (`proxmox-boot-tool kernel pin <versione>`) prima di riavviare, altrimenti ripartirà il kernel vecchio. Se invece scegli il kernel con una voce GRUB personalizzata (es. con parametri VFIO), **non usare il pin**: potrebbe far partire la voce standard senza i tuoi parametri.

---

# 🇬🇧 Proxmox Host Updater (English)

## 🚀 Proxmox Host Updater (v2.0.2)

[![Bash Script](https://img.shields.io/badge/language-Bash-4EAA25.svg)](https://www.gnu.org/software/bash/)
[![Proxmox](https://img.shields.io/badge/Platform-Proxmox-E57020.svg)](https://www.proxmox.com)

Bash script to safely update the operating system of a Proxmox VE host: it syncs repositories, runs `dist-upgrade`, cleans up obsolete files and checks whether a reboot is needed. Version 2.0.0 adds **error checking**, **detached execution** (safe over SSH/Tailscale), **disk space checks**, a **per-series kernel check** that respects the pinned kernel, and **Home Assistant notifications**.

---

## 🌟 Version 2.0.0 Highlights

- **Stops at the first error:** if `apt-get update` or `dist-upgrade` fails (e.g., no network, unreachable repository, full disk), the script stops and reports the reason instead of carrying on.
- **Proxmox without subscription (2.0.1):** if the only errors come from the enterprise repository (401), the script flags them with ⚠️ and carries on with the other repositories.
- **Non-interactive:** no configuration file prompts during the update; your configurations are kept (`--force-confold`). Ideal for cron.
- **Background execution (`bg`):** the script relaunches itself detached from the session with `setsid`. If SSH or the VPN drops, `apt`/`dpkg` are not interrupted midway.
- **Disk space check:** before updating it checks `/` (at least 2 GB free) and, if they are separate partitions, `/boot` and `/boot/efi`.
- **Per-series kernel check:** the reboot check only considers the series of the running kernel (e.g., `6.8.x`). A newer series installed (e.g., `7.x`) no longer triggers the warning. The kernel pinned with `proxmox-boot-tool kernel pin` is taken into account.
- **Waits for the apt lock:** if an update is already running (e.g., from the Proxmox GUI), it waits up to 10 minutes instead of failing.
- **Complete report:** number and list of updated packages, Proxmox VE version before and after (e.g., `8.4.1 → 8.4.5`), and a notice if the CPU microcode was updated.
- **`check` mode:** only checks for available updates and kernel status, without installing anything.
- **Home Assistant notifications (`ha`):** short summary on your phone and full report in HA persistent notifications, with the server name in the title.
- **Log file:** all output is saved to `/root/pve_update.log`.

---

## 🛠️ Requirements

- **Host:** Proxmox VE, run as `root`.
- **Packages:** `curl` and `python3` for Home Assistant notifications (included in Proxmox VE).

## 📥 Installation

```bash
wget -qO /root/update-proxmox.sh https://github.com/fcaronte/proxmox_update_host/raw/refs/heads/main/update-proxmox.sh
chmod +x /root/update-proxmox.sh
```

`bg` mode requires the script to be saved as a file (as above), because it relaunches itself.

---

## 🚀 Usage

| Command | Description |
| --- | --- |
| `update-proxmox.sh` | Full update in the foreground. |
| `update-proxmox.sh bg` | Full update detached from the session, with a live log (**recommended** over SSH/VPN). `Ctrl+C` closes the log without stopping the update. |
| `update-proxmox.sh bg ha` | Same as above, with a Home Assistant notification. |
| `update-proxmox.sh check` | Check only: available updates and kernel status, nothing installed. |
| `update-proxmox.sh check ha` | Check with a notification **only when there is something to do**. Suitable for cron. |

---

## 🧠 Kernel check

The script detects the series of the running kernel (e.g., `6.8` from `6.8.12-11-pve`) and compares only the kernels of that series installed in `/boot`. It also considers which kernel will actually boot next:

1. the kernel pinned with `proxmox-boot-tool kernel pin`, if any;
2. with GRUB and `GRUB_DEFAULT=0`, the kernel of the **first menu entry**, including custom entries (e.g., a `Kernel 6.8 + VFIO Passthrough` entry in `/etc/grub.d/`);
3. with systemd-boot, the newest installed kernel.

If it can't be determined (e.g., `GRUB_DEFAULT=saved`), the script gives no next-boot warnings.

Example with `6.8.12-11`, `6.8.12-13` and `7.0.2` installed:

| Running kernel | Pin | Result |
| --- | --- | --- |
| 6.8.12-11 | 6.8.12-13 | 🔁 Reboot required: 6.8.12-11 → 6.8.12-13 |
| 6.8.12-11 | 6.8.12-11 | ⚠️ 6.8.12-13 available but the pin points to the old one: update the pin before rebooting |
| 6.8.12-13 | 6.8.12-13 | ✅ Kernel up to date |
| 6.8.12-13 | none, first GRUB entry = 6.8.12-13 | ✅ Kernel up to date |
| 6.8.12-13 | none, first GRUB entry = 7.0.2 | ✅ Up to date, but ⚠️ the next reboot would start 7.0.2 |

To always check a specific series instead of the running one, set `KERNEL_SERIES="6.8"`.

The script also flags a recommended reboot if the CPU microcode was updated (`intel-microcode` / `amd64-microcode`) or if `/var/run/reboot-required` exists.

---

## ⚙️ Configuration

Settings live in the `USER CONFIG` section at the top of the script:

| Variable | Default | Description |
| --- | --- | --- |
| `LOG_FILE` | `/root/pve_update.log` | Log file. |
| `KERNEL_SERIES` | *(empty)* | Kernel series to check. Empty = running series. |
| `MIN_FREE_MB` | `2048` | Minimum free MB on `/` to update. |
| `BOOT_MIN_FREE_MB` | `200` | Minimum free MB on `/boot` and `/boot/efi` (if separate). |
| `DISK_WARN_PCT` | `85` | Warning above this usage %. |
| `LOCK_TIMEOUT` | `600` | Seconds to wait if apt is already in use. |
| `HA_PUSH_MAX` | `350` | Maximum length of the push notification. |
| `HA_PERSISTENT` | `true` | Full report in HA persistent notifications. |
| `HA_CLICK_URL` | *(empty)* | HA page opened when tapping the notification (e.g., `/lovelace/0`). |

---

## 🔑 Home Assistant Integration

The script uses the same file as the other scripts (`update-lxc.sh`, `update-os-lxc.sh`). Create `/root/ha_secret.conf`:

```bash
HA_URL="https://your-ha.duckdns.org/api/services/notify/mobile_app_your_phone"
HA_TOKEN="Bearer YOUR_LONG_LIVED_TOKEN"
```

The token must belong to an administrator user to create persistent notifications. The notification title is `Proxmox Update - <server>` (or `Proxmox Check - <server>`), with 🔁 when a reboot is needed and ⚠️ on errors or warnings. See the Italian section above for an example (notification texts are in Italian).

---

## 📋 What exactly does the script do?

1. **`apt-get update`**: refreshes the package lists. Stops on error (errors from the enterprise repository alone are a warning).
2. **Disk space check** on `/`, `/boot` and `/boot/efi` (only when there are updates to install).
3. **`apt-get dist-upgrade`**: updates the system handling dependency changes (recommended for Proxmox), non-interactively.
4. **`apt-get autoremove --purge`** and **`apt-get autoclean`**: remove orphaned packages, old kernels no longer needed and obsolete cache.
5. **Reboot check**: per-series kernel (with pin), CPU microcode and `/var/run/reboot-required`.

## ⏰ Automatic execution (cron)

The log is already written to `/root/pve_update.log`, no redirection needed. Open the crontab with `crontab -e` and add, for example:

```bash
# Every day at 08:00: notify only if there are updates or a reboot to do
0 8 * * * /root/update-proxmox.sh check ha

# Every Monday at 03:00: full update with notification
0 3 * * 1 /root/update-proxmox.sh ha
```

## ⚠️ Warnings

- **Reboot:** the script reports when a reboot is needed but **never reboots the host** automatically. Plan the reboot yourself, when containers and VMs can be stopped.
- **Configurations:** with `--force-confold` your modified configurations are kept; the new versions shipped by packages are saved as `.dpkg-dist` files.
- **Pinned kernel:** if you use a pin, update it (`proxmox-boot-tool kernel pin <version>`) before rebooting, otherwise the old kernel will boot again. If you select the kernel with a custom GRUB entry (e.g., with VFIO parameters), **don't use the pin**: it could boot the standard entry without your parameters.

---

*Creato per semplificare la manutenzione quotidiana di Proxmox. / Made to simplify everyday Proxmox maintenance.*
