#!/bin/bash

set -euo pipefail
umask 077

export HOME=/home/container
export WINEPREFIX=/home/container/.wine
export WINEARCH=win64
export WINEDEBUG=-all
export DISPLAY=:99
export LANG=C.UTF-8
export LC_ALL=C.UTF-8
export WINEDLLOVERRIDES="mscoree=d;mshtml=d;winemenubuilder.exe=d"

readonly HOME_DIR=/home/container
readonly MT5_DIR=/home/container/MT5
readonly EXPERTS_DIR=/home/container/MT5/MQL5/Experts
readonly STATE_DIR=/home/container/.mt5actyl
readonly STAGING_DIR=/home/container/.mt5-staging
readonly OLD_DIR=/home/container/.mt5-old
readonly VNC_DIR=/home/container/.vnc
readonly PREFIX_MARKER=/home/container/.wine/.mt5actyl-prefix-ok
readonly WINVER_MARKER=/home/container/.wine/.mt5actyl-win11
readonly STARTUP_INI=/home/container/MT5/startup.ini
readonly STARTUP_INI_WIN='Z:\home\container\MT5\startup.ini'
readonly EA_CONFIG=/home/container/MT5/ea-config.yml
readonly PRESETS_DIR=/home/container/MT5/MQL5/Presets
readonly EA_PRESET_NAME=mt5actyl.set

readonly MT5_SETUP_URL='https://download.mql5.com/cdn/web/metaquotes.software.corp/mt5/mt5setup.exe'
readonly MT5_SIGNER_REGEX='/O=MetaQuotes Ltd/CN=MetaQuotes Ltd$'
readonly CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt

readonly DISPLAY_NUM=99
readonly SCREEN_WIDTH=1280
readonly SCREEN_HEIGHT=800
readonly SCREEN_DEPTH=24
readonly KASM_USER=mt5
readonly KASM_PASSWD_FILE=/home/container/.kasmpasswd
readonly KASM_CERT=/home/container/.vnc/cert.pem
readonly KASM_KEY=/home/container/.vnc/key.pem
readonly KASM_SELFSIGNED_MARKER=/home/container/.vnc/.mt5actyl-selfsigned

readonly DISPLAY_TIMEOUT=30
readonly WINEBOOT_TIMEOUT=600
readonly INSTALL_TIMEOUT=1800
readonly INSTALL_STALL_TIMEOUT=420
readonly COMPILE_TIMEOUT=180
readonly STOP_TIMEOUT=20
readonly RESTART_GRACE=30
readonly PASSWORD_SCRUB_DELAY=60

GUI_ACTIVE=0
XVFB_PID=""
OPENBOX_PID=""
HELPER_PIDS=()
JOB_PID=""
MT5_PASSWORD_VALUE=""
VNC_PASSWORD_VALUE=""
INI_LOGIN=""
INI_SERVER=""
INI_EXPERT=""
INI_EXPERT_PARAMS=""
INI_SYMBOL=""
INI_PERIOD=""

log()  { printf '[MT5Actyl] %s\n' "$*"; }
warn() { printf '[MT5Actyl] ATTENTION : %s\n' "$*"; }
err()  { printf '[MT5Actyl] ERREUR : %s\n' "$*"; }
die()  { err "$*"; exit 1; }

has_control_chars() {
  [[ "$1" == *[[:cntrl:]]* ]]
}

to_win_path() {
  printf 'Z:%s' "${1//\//\\}"
}

find_ci() {
  local dir="$1" name="$2" found
  found="$(find "${dir}" -maxdepth 1 -type f -iname "${name}" -print -quit 2>/dev/null)"
  [[ -n "${found}" ]] || return 1
  printf '%s' "${found}"
}

run_job() {
  local limit="$1" pid rc=0
  shift
  setsid timeout -k 10 "${limit}" "$@" &
  pid=$!
  JOB_PID="${pid}"
  wait "${pid}" || rc=$?
  JOB_PID=""
  return "${rc}"
}

terminal_running() {
  pgrep -u "$(id -u)" -fi 'terminal64\.exe' >/dev/null 2>&1
}

validate_environment() {
  local re_login='^[0-9]{1,20}$'
  local re_server='^[A-Za-z0-9._ -]{1,64}$'
  local re_expert='^[A-Za-z0-9._/ -]{1,128}$'
  local re_symbol='^[A-Za-z0-9._#-]{1,32}$'
  local re_port='^[0-9]{1,5}$'
  local name value

  MT5_PASSWORD_VALUE="${MT5_PASSWORD:-}"
  VNC_PASSWORD_VALUE="${VNC_PASSWORD:-}"
  unset MT5_PASSWORD VNC_PASSWORD

  for name in MT5_LOGIN MT5_SERVER MT5_EXPERT MT5_SYMBOL MT5_PERIOD ENABLE_GUI SERVER_PORT; do
    value="${!name:-}"
    if has_control_chars "${value}"; then
      die "La variable ${name} contient un caractere de controle (retour a la ligne, tabulation...)."
    fi
  done
  if has_control_chars "${MT5_PASSWORD_VALUE}"; then
    die "La variable MT5_PASSWORD contient un caractere de controle."
  fi
  if has_control_chars "${VNC_PASSWORD_VALUE}"; then
    die "La variable VNC_PASSWORD contient un caractere de controle."
  fi

  INI_LOGIN="${MT5_LOGIN:-}"
  INI_SERVER="${MT5_SERVER:-}"
  INI_EXPERT="${MT5_EXPERT:-}"
  INI_SYMBOL="${MT5_SYMBOL:-}"
  INI_PERIOD="${MT5_PERIOD:-}"

  if [[ -n "${INI_LOGIN}" && ! "${INI_LOGIN}" =~ ${re_login} ]]; then
    die "MT5_LOGIN doit etre un numero de compte compose uniquement de chiffres."
  fi
  if [[ -n "${INI_SERVER}" && ! "${INI_SERVER}" =~ ${re_server} ]]; then
    die "MT5_SERVER contient des caracteres non autorises (lettres, chiffres, espace, point, tiret, underscore)."
  fi
  if (( ${#MT5_PASSWORD_VALUE} > 64 )); then
    die "MT5_PASSWORD depasse 64 caracteres."
  fi

  if [[ -n "${INI_EXPERT}" ]]; then
    if [[ ! "${INI_EXPERT}" =~ ${re_expert} ]]; then
      die "MT5_EXPERT contient des caracteres non autorises."
    fi
    if [[ "${INI_EXPERT}" == *..* || "${INI_EXPERT}" == /* ]]; then
      die "MT5_EXPERT doit etre un chemin relatif a MQL5/Experts, sans '..'."
    fi
    INI_EXPERT="${INI_EXPERT%.ex5}"
    INI_EXPERT="${INI_EXPERT%.mq5}"
    INI_EXPERT="${INI_EXPERT//\//\\}"
  fi

  if [[ -n "${INI_SYMBOL}" && ! "${INI_SYMBOL}" =~ ${re_symbol} ]]; then
    die "MT5_SYMBOL contient des caracteres non autorises."
  fi

  case "${INI_PERIOD}" in
    ""|M1|M5|M15|M30|H1|H4|D1|W1|MN1) ;;
    *) die "MT5_PERIOD doit valoir M1, M5, M15, M30, H1, H4, D1, W1 ou MN1." ;;
  esac

  ENABLE_GUI="${ENABLE_GUI:-0}"
  case "${ENABLE_GUI}" in
    0|1) ;;
    *) die "ENABLE_GUI doit valoir 0 ou 1." ;;
  esac

  if [[ "${ENABLE_GUI}" == "1" ]]; then
    SERVER_PORT="${SERVER_PORT:-}"
    if [[ ! "${SERVER_PORT}" =~ ${re_port} ]] || (( 10#${SERVER_PORT} < 1024 || 10#${SERVER_PORT} > 65535 )); then
      die "SERVER_PORT doit etre un port compris entre 1024 et 65535 pour activer le GUI."
    fi
    SERVER_PORT="$((10#${SERVER_PORT}))"
  fi

  if [[ -z "${INI_LOGIN}" || -z "${INI_SERVER}" ]]; then
    warn "MT5_LOGIN ou MT5_SERVER est vide : MT5 utilisera le compte deja enregistre, s'il existe."
  fi
  if [[ -n "${INI_EXPERT}" && -z "${INI_SYMBOL}" ]]; then
    warn "MT5_EXPERT est defini sans MT5_SYMBOL : MT5 choisira lui-meme le graphique."
  fi
}

wait_for_display() {
  local watched_pid="${1:-}" deadline=$((SECONDS + DISPLAY_TIMEOUT))
  while (( SECONDS < deadline )); do
    if xdpyinfo -display "${DISPLAY}" >/dev/null 2>&1; then
      return 0
    fi
    if [[ -n "${watched_pid}" ]] && ! kill -0 "${watched_pid}" 2>/dev/null; then
      return 1
    fi
    sleep 0.2
  done
  return 1
}

prepare_x11_runtime() {
  mkdir -p /tmp/.X11-unix
  chmod 1777 /tmp/.X11-unix
  rm -f "/tmp/.X${DISPLAY_NUM}-lock" "/tmp/.X11-unix/X${DISPLAY_NUM}"
}

start_xvfb() {
  log "Demarrage du display virtuel Xvfb ${DISPLAY} (${SCREEN_WIDTH}x${SCREEN_HEIGHT}, ${SCREEN_DEPTH} bits), sans acces distant."
  prepare_x11_runtime
  setsid Xvfb "${DISPLAY}" \
    -screen 0 "${SCREEN_WIDTH}x${SCREEN_HEIGHT}x${SCREEN_DEPTH}" \
    -nolisten tcp -noreset >"${STATE_DIR}/xvfb.log" 2>&1 &
  XVFB_PID=$!
  if ! wait_for_display "${XVFB_PID}"; then
    err "Le display ${DISPLAY} n'a pas repondu en ${DISPLAY_TIMEOUT} secondes."
    tail -n 20 "${STATE_DIR}/xvfb.log" 2>/dev/null || true
    return 1
  fi
  log "Display ${DISPLAY} pret."
}

ensure_tls_certificate() {
  if [[ -f "${KASM_CERT}" && -f "${KASM_KEY}" ]]; then
    if [[ ! -f "${KASM_SELFSIGNED_MARKER}" ]]; then
      if ! openssl x509 -in "${KASM_CERT}" -noout >/dev/null 2>&1 ||
         ! openssl pkey -in "${KASM_KEY}" -noout >/dev/null 2>&1; then
        err "Le certificat fourni (.vnc/cert.pem et .vnc/key.pem) est illisible ou invalide."
        return 1
      fi
      chmod 600 "${KASM_KEY}" || return 1
      log "Certificat TLS fourni par le client utilise pour le GUI."
      return 0
    fi
    if openssl x509 -in "${KASM_CERT}" -noout -checkend 2592000 >/dev/null 2>&1; then
      return 0
    fi
    log "Le certificat auto-signe expire bientot, renouvellement."
  fi

  log "Generation d'un certificat TLS auto-signe pour le GUI."
  rm -f "${KASM_CERT}" "${KASM_KEY}"
  if ! openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 365 \
        -subj "/O=MT5Actyl/CN=MetaTrader 5" \
        -addext "subjectAltName=DNS:localhost" \
        -keyout "${KASM_KEY}" -out "${KASM_CERT}" >/dev/null 2>&1; then
    err "Impossible de generer le certificat TLS."
    return 1
  fi
  chmod 600 "${KASM_KEY}" "${KASM_CERT}" || return 1
  : >"${KASM_SELFSIGNED_MARKER}" || return 1
}

configure_vnc_user() {
  rm -f "${KASM_PASSWD_FILE}"
  if ! printf '%s\n%s\n' "${VNC_PASSWORD_VALUE}" "${VNC_PASSWORD_VALUE}" |
       kasmvncpasswd -u "${KASM_USER}" -w "${KASM_PASSWD_FILE}" >/dev/null 2>&1; then
    err "Impossible d'enregistrer le mot de passe du GUI."
    return 1
  fi
  if ! grep -q "^${KASM_USER}:" "${KASM_PASSWD_FILE}" 2>/dev/null; then
    err "Le fichier de mots de passe du GUI n'a pas ete cree correctement."
    return 1
  fi
  chmod 600 "${KASM_PASSWD_FILE}" || return 1
}

write_kasmvnc_config() {
  cat >"${VNC_DIR}/kasmvnc.yaml" <<EOF
desktop:
  resolution:
    width: ${SCREEN_WIDTH}
    height: ${SCREEN_HEIGHT}
  allow_resize: false
  pixel_depth: ${SCREEN_DEPTH}

network:
  protocol: http
  interface: 0.0.0.0
  websocket_port: ${SERVER_PORT}
  use_ipv4: true
  use_ipv6: false
  ssl:
    pem_certificate: ${KASM_CERT}
    pem_key: ${KASM_KEY}
    require_ssl: true

security:
  brute_force_protection:
    blacklist_threshold: 5
    blacklist_timeout: 10

server:
  advanced:
    kasm_password_file: ${KASM_PASSWD_FILE}

command_line:
  prompt: false
EOF
  chmod 600 "${VNC_DIR}/kasmvnc.yaml"
}

start_kasmvnc() {
  log "Demarrage de l'interface graphique KasmVNC (HTTPS uniquement, authentification obligatoire)."
  mkdir -p "${VNC_DIR}" || return 1
  chmod 700 "${VNC_DIR}" || return 1
  rm -f "${VNC_DIR}"/*.pid "${VNC_DIR}"/*.log
  prepare_x11_runtime || return 1

  ensure_tls_certificate || return 1
  configure_vnc_user || return 1
  write_kasmvnc_config || return 1
  : >"${VNC_DIR}/.de-was-selected" || return 1

  GUI_ACTIVE=1
  if ! setsid -w timeout -k 5 60 kasmvncserver ":${DISPLAY_NUM}" -noxstartup -noreset \
        >"${STATE_DIR}/kasmvnc.log" 2>&1; then
    err "KasmVNC n'a pas demarre. Dernieres lignes du journal :"
    tail -n 20 "${STATE_DIR}/kasmvnc.log" 2>/dev/null || true
    return 1
  fi
  setsid openbox >/dev/null 2>&1 &
  OPENBOX_PID=$!

  if ! wait_for_display; then
    err "Le display ${DISPLAY} (KasmVNC) n'a pas repondu en ${DISPLAY_TIMEOUT} secondes."
    dump_display_logs
    return 1
  fi

  log "Display ${DISPLAY} pret."
  log "GUI disponible sur https://ADRESSE-DU-SERVEUR:${SERVER_PORT} (utilisateur : ${KASM_USER})."
  log "Pensez a desactiver le GUI (ENABLE_GUI=0) des que vous n'en avez plus besoin."
}

stop_display() {
  if (( GUI_ACTIVE )); then
    if [[ -n "${OPENBOX_PID}" ]]; then
      kill "${OPENBOX_PID}" 2>/dev/null
      OPENBOX_PID=""
    fi
    setsid -w timeout -k 5 15 kasmvncserver -kill ":${DISPLAY_NUM}" >/dev/null 2>&1
    GUI_ACTIVE=0
  fi
  if [[ -n "${XVFB_PID}" ]]; then
    kill "${XVFB_PID}" 2>/dev/null
    wait "${XVFB_PID}" 2>/dev/null
    XVFB_PID=""
  fi
  return 0
}

start_display() {
  if [[ "${ENABLE_GUI}" == "1" ]]; then
    if [[ -z "${VNC_PASSWORD_VALUE}" ]] || (( ${#VNC_PASSWORD_VALUE} < 12 )); then
      err "ENABLE_GUI=1 mais VNC_PASSWORD est vide ou fait moins de 12 caracteres."
      err "Le GUI n'est PAS demarre. MT5 continue sans acces distant."
    elif (( ${#VNC_PASSWORD_VALUE} > 64 )); then
      err "VNC_PASSWORD depasse 64 caracteres. Le GUI n'est PAS demarre."
    elif start_kasmvnc; then
      VNC_PASSWORD_VALUE=""
      return 0
    else
      err "Le GUI n'a pas pu demarrer. MT5 continue sans acces distant."
      stop_display
    fi
  fi
  VNC_PASSWORD_VALUE=""
  rm -f "${KASM_PASSWD_FILE}"
  start_xvfb || die "Display non disponible, arret."
}

ensure_wine_prefix() {
  if [[ -f "${PREFIX_MARKER}" ]]; then
    return 0
  fi
  log "Creation du prefixe Wine (plusieurs minutes au premier demarrage)..."
  rm -rf "${WINEPREFIX}"
  run_job "${WINEBOOT_TIMEOUT}" wineboot --init >/dev/null 2>&1 ||
    die "L'initialisation de Wine a echoue (wineboot --init)."
  timeout 120 wineserver -w >/dev/null 2>&1 || true
  [[ -f "${WINEPREFIX}/system.reg" ]] ||
    die "Le prefixe Wine est incomplet apres l'initialisation."
  : >"${PREFIX_MARKER}"
  log "Prefixe Wine pret ($(wine --version 2>/dev/null || echo 'version inconnue'))."
}

ensure_windows_version() {
  if [[ -f "${WINVER_MARKER}" ]]; then
    return 0
  fi
  log "Configuration du prefixe Wine en Windows 11."
  run_job 300 wine winecfg -v win11 >/dev/null 2>&1 ||
    die "Impossible de configurer la version de Windows du prefixe Wine."
  timeout 120 wineserver -w >/dev/null 2>&1 || true
  : >"${WINVER_MARKER}"
}

verify_installer_signature() {
  local file="$1" report signer
  if ! report="$(osslsigncode verify -in "${file}" \
        -CAfile "${CA_BUNDLE}" -TSA-CAfile "${CA_BUNDLE}" 2>&1)"; then
    err "Signature Authenticode invalide pour l'installeur telecharge."
    return 1
  fi
  if ! grep -q '^Signature verification: ok$' <<<"${report}"; then
    err "La verification de signature n'a pas abouti."
    return 1
  fi
  signer="$(awk '
    /^Signer.s certificate:/ { in_block = 1; next }
    in_block && /Subject:/   { sub(/^[ \t]*Subject:[ \t]*/, ""); print; exit }
  ' <<<"${report}")"
  if [[ ! "${signer}" =~ ${MT5_SIGNER_REGEX} ]]; then
    err "L'installeur n'est pas signe par MetaQuotes."
    return 1
  fi
  log "Signature Authenticode valide (signataire : ${signer##*/CN=})."
}

download_installer() {
  local target="$1"
  rm -f "${target}" "${target}.part"
  log "Telechargement de l'installeur officiel MetaTrader 5 (HTTPS)..."
  if ! run_job 900 curl --fail --silent --show-error --location \
        --proto '=https' --proto-redir '=https' --tlsv1.2 \
        --retry 3 --retry-delay 5 --connect-timeout 20 --max-time 600 \
        --output "${target}.part" "${MT5_SETUP_URL}"; then
    rm -f "${target}.part"
    die "Telechargement de l'installeur impossible."
  fi
  if ! verify_installer_signature "${target}.part"; then
    rm -f "${target}.part"
    die "Installeur refuse : installation abandonnee."
  fi
  mv -f "${target}.part" "${target}"
}

find_prefix_install_dir() {
  local exe
  exe="$(find "${WINEPREFIX}/drive_c" -maxdepth 3 -type f -iname 'terminal64.exe' -print -quit 2>/dev/null)"
  [[ -n "${exe}" ]] || return 1
  dirname "${exe}"
}

dump_display_logs() {
  local file
  for file in "${STATE_DIR}/xvfb.log" "${STATE_DIR}/kasmvnc.log" "${VNC_DIR}"/*.log; do
    [[ -s "${file}" ]] || continue
    log "--- ${file##*/} (30 dernieres lignes)"
    tail -n 30 "${file}" 2>/dev/null | tr -d '\r' | tr -d '\000-\010\013-\037\177' || true
  done
}

display_alive() {
  xdpyinfo -display "${DISPLAY}" >/dev/null 2>&1
}

install_diagnostics() {
  local size procs wins state
  size="$(du -sm "${WINEPREFIX}" 2>/dev/null | cut -f1)"
  procs="$(pgrep -u "$(id -u)" -afi '\.exe' 2>/dev/null | grep -oiE '[A-Za-z0-9_.-]+\.exe' | sort -u | tr '\n' ' ' | tr -d '[:cntrl:]')"
  wins="$(xwininfo -root -tree 2>/dev/null | grep -oE '"[^"]+"' | sort -u | head -n 12 | tr '\n' ' ' | tr -d '[:cntrl:]')"
  if display_alive; then state="actif"; else state="INACCESSIBLE"; fi
  log "Installation : prefixe ${size:-?} Mo | display : ${state} | processus : ${procs:-aucun} | fenetres : ${wins:-aucune}"
}

wait_for_install_completion() {
  local deadline=$((SECONDS + INSTALL_TIMEOUT)) missing_since=${SECONDS}
  local next_report=$((SECONDS + 30)) last_change=${SECONDS}
  local dir size last="" stable=0 total last_total=""
  while (( SECONDS < deadline )); do
    if dir="$(find_prefix_install_dir)"; then
      size="$(du -s "${dir}" 2>/dev/null | cut -f1)"
      if [[ -n "${size}" && "${size}" == "${last}" ]]; then
        stable=$((stable + 1))
        if (( stable >= 6 )); then
          return 0
        fi
      else
        stable=0
      fi
      last="${size}"
    elif pgrep -u "$(id -u)" -fi 'mt5setup' >/dev/null 2>&1; then
      missing_since=${SECONDS}
    elif (( SECONDS - missing_since > 60 )); then
      err "L'installeur s'est termine sans installer MetaTrader 5."
      return 1
    fi
    if (( SECONDS >= next_report )); then
      next_report=$((SECONDS + 30))
      install_diagnostics
      if ! display_alive; then
        err "Le display ${DISPLAY} ne repond plus : l'installeur ne peut pas ouvrir de fenetre."
        dump_display_logs
        return 1
      fi
      total="$(du -s "${WINEPREFIX}" 2>/dev/null | cut -f1)"
      if [[ "${total}" != "${last_total}" ]]; then
        last_total="${total}"
        last_change=${SECONDS}
      elif (( SECONDS - last_change > INSTALL_STALL_TIMEOUT )); then
        err "L'installeur ne progresse plus depuis ${INSTALL_STALL_TIMEOUT} secondes."
        return 1
      fi
    fi
    sleep 5
  done
  err "Delai d'installation depasse (${INSTALL_TIMEOUT} secondes)."
  return 1
}

finalize_install() {
  if [[ -d "${MT5_DIR}" ]]; then
    cp -a "${MT5_DIR}/." "${STAGING_DIR}/"
    rm -rf "${OLD_DIR}"
    mv "${MT5_DIR}" "${OLD_DIR}"
  fi
  mv "${STAGING_DIR}" "${MT5_DIR}"
  rm -rf "${OLD_DIR}"
}

install_mt5() {
  local setup="${HOME_DIR}/.mt5setup.exe" src

  rm -rf "${STAGING_DIR}.tmp"

  if find_ci "${MT5_DIR}" 'terminal64.exe' >/dev/null; then
    rm -rf "${STAGING_DIR}" "${OLD_DIR}"
    rm -f "${setup}" "${setup}.part"
    return 0
  fi

  if find_ci "${STAGING_DIR}" 'terminal64.exe' >/dev/null; then
    log "Reprise d'une installation interrompue."
    if [[ ! -d "${MT5_DIR}" && -d "${OLD_DIR}" ]]; then
      mv "${OLD_DIR}" "${MT5_DIR}"
    fi
    finalize_install
    return 0
  fi
  rm -rf "${STAGING_DIR}"

  log "Premier demarrage : installation de MetaTrader 5. Cette etape peut durer 5 a 15 minutes."
  ensure_wine_prefix
  ensure_windows_version
  download_installer "${setup}"

  if ! display_alive; then
    err "Le display ${DISPLAY} ne repond plus avant l'installation."
    dump_display_logs
    die "Display non disponible, arret."
  fi
  log "Installation silencieuse de MetaTrader 5 en cours..."
  WINEDEBUG=err+all,fixme-all setsid timeout -k 10 "${INSTALL_TIMEOUT}" wine "${setup}" /auto \
    >"${STATE_DIR}/install.log" 2>&1 &
  JOB_PID=$!
  if ! wait_for_install_completion; then
    install_diagnostics
    err "Dernieres lignes du journal de l'installeur (.mt5actyl/install.log) :"
    tail -n 20 "${STATE_DIR}/install.log" 2>/dev/null | tr -d '\r' | tr -d '\000-\010\013-\037\177' || true
    die "MetaTrader 5 n'a pas ete installe. Relancez le serveur pour reessayer."
  fi
  kill "${JOB_PID}" 2>/dev/null || true
  JOB_PID=""

  timeout 30 wineserver -k >/dev/null 2>&1 || true
  timeout 60 wineserver -w >/dev/null 2>&1 || true
  rm -f "${setup}"

  src="$(find_prefix_install_dir)" || die "Dossier d'installation de MetaTrader 5 introuvable."
  mv "${src}" "${STAGING_DIR}.tmp"
  mv "${STAGING_DIR}.tmp" "${STAGING_DIR}"
  finalize_install

  find_ci "${MT5_DIR}" 'terminal64.exe' >/dev/null ||
    die "Installation incomplete : terminal64.exe absent de ${MT5_DIR}."
  log "MetaTrader 5 installe dans ${MT5_DIR} (mode portable)."
  log "Espace disque utilise : $(du -sh "${HOME_DIR}" 2>/dev/null | cut -f1) sur le volume du serveur."
}

read_compile_log() {
  local file="$1"
  { iconv -f UTF-16 -t UTF-8 "${file}" 2>/dev/null ||
    iconv -f UTF-16LE -t UTF-8 "${file}" 2>/dev/null ||
    true; } | tr -d '\r' | tr -d '\000-\010\013-\037\177'
}

report_compilation() {
  local rel="$1" ex5="$2" logfile="$3" text result errors warnings
  local re_result='([0-9]+) errors?, ([0-9]+) warnings?'

  if [[ ! -f "${logfile}" ]]; then
    err "Compilation ${rel} : ECHEC (aucun journal produit par MetaEditor)."
    return 0
  fi
  text="$(read_compile_log "${logfile}")"
  result="$(grep -iE "${re_result}" <<<"${text}" | tail -n 1 || true)"
  shopt -s nocasematch
  if [[ "${result}" =~ ${re_result} ]]; then
    errors="${BASH_REMATCH[1]}"
    warnings="${BASH_REMATCH[2]}"
  else
    errors="?"
    warnings="?"
  fi
  shopt -u nocasematch

  if [[ "${errors}" == "0" && -f "${ex5}" ]]; then
    log "Compilation ${rel} : OK (${warnings} avertissement(s))."
    return 0
  fi
  err "Compilation ${rel} : ECHEC (${errors} erreur(s), ${warnings} avertissement(s))."
  { grep -iE ' : error ' <<<"${text}" || true; } | head -n 15 | while IFS= read -r line; do
    printf '[MT5Actyl]     %s\n' "${line}"
  done
}

compile_experts() {
  local editor bat="${STATE_DIR}/compile.bat" src ex5 rel logfile
  local compiled=0
  local -a sources=()
  local re_safe='^[A-Za-z0-9 ._/()+#-]+$'

  [[ -d "${EXPERTS_DIR}" ]] || return 0
  if ! editor="$(find_ci "${MT5_DIR}" 'metaeditor64.exe')"; then
    warn "MetaEditor introuvable : compilation automatique ignoree."
    return 0
  fi

  mapfile -d '' sources < <(find "${EXPERTS_DIR}" -type f -iname '*.mq5' -print0 | sort -z)

  for src in "${sources[@]}"; do
    ex5="${src%.*}.ex5"
    if [[ -f "${ex5}" && ! "${src}" -nt "${ex5}" ]]; then
      continue
    fi
    rel="${src#"${MT5_DIR}/MQL5/"}"
    if [[ ! "${src}" =~ ${re_safe} ]]; then
      warn "Compilation ${rel//[^[:print:]]/?} : ignoree, le chemin contient des caracteres non pris en charge (accents ou symboles). Renommez le fichier."
      continue
    fi

    logfile="${src%.*}.log"
    rm -f "${logfile}"
    printf '@echo off\r\n"%s" /portable /compile:"%s" /log\r\n' \
      "$(to_win_path "${editor}")" "$(to_win_path "${src}")" >"${bat}"

    log "Compilation de ${rel}..."
    run_job "${COMPILE_TIMEOUT}" wine cmd /c "$(to_win_path "${bat}")" >/dev/null 2>&1 || true
    report_compilation "${rel}" "${ex5}" "${logfile}"
    compiled=$((compiled + 1))
  done
  rm -f "${bat}"

  if (( compiled == 0 )); then
    log "Compilation : aucun Expert Advisor a recompiler."
  else
    log "Compilation terminee : ${compiled} fichier(s) traite(s)."
  fi
}

write_ea_config_template() {
  [[ -e "${EA_CONFIG}" || -L "${EA_CONFIG}" ]] && return 0
  cat >"${EA_CONFIG}" <<'EOF'
# Parametres (inputs) de l'Expert Advisor lance par MT5_EXPERT.
# Une ligne par parametre, au format  nom: valeur
# Le nom doit etre exactement celui de l'input dans le code de l'EA.
# Redemarrez le serveur apres chaque modification.
#
# Exemples (retirez le # en debut de ligne) :
# LotSize: 0.10
# MagicNumber: 12345
# UseTrailingStop: true
# ApiUrl: "https://exemple.com/api"
EOF
  chmod 600 "${EA_CONFIG}"
}

reject_ea_config() {
  err "ea-config.yml : $*"
  err "L'Expert Advisor n'est PAS lance, pour eviter un demarrage avec de mauvais parametres. Corrigez le fichier puis redemarrez."
  INI_EXPERT=""
  INI_EXPERT_PARAMS=""
}

load_ea_config() {
  local line key value lineno=0 i tmp
  local re_blank='^[[:space:]]*(#.*)?$'
  local re_line='^([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*:[[:space:]]*(.*)$'
  local -a keys=() values=()
  local -A seen=()

  INI_EXPERT_PARAMS=""
  rm -f "${PRESETS_DIR}/${EA_PRESET_NAME}"
  write_ea_config_template || true
  if [[ ! -f "${EA_CONFIG}" || -L "${EA_CONFIG}" ]]; then
    return 0
  fi
  if (( $(stat -c %s "${EA_CONFIG}" 2>/dev/null || echo 0) > 65536 )); then
    reject_ea_config "fichier trop volumineux (64 Ko maximum)."
    return 0
  fi

  while IFS= read -r line || [[ -n "${line}" ]]; do
    lineno=$((lineno + 1))
    line="${line%$'\r'}"
    line="${line//$'\t'/ }"
    if has_control_chars "${line}"; then
      reject_ea_config "ligne ${lineno} : caractere de controle interdit."
      return 0
    fi
    if [[ "${line}" =~ ${re_blank} || "${line}" == "---" ]]; then
      continue
    fi
    if [[ ! "${line}" =~ ${re_line} ]]; then
      reject_ea_config "ligne ${lineno} : format attendu 'nom: valeur' (sans indentation, sans liste)."
      return 0
    fi
    key="${BASH_REMATCH[1]}"
    value="${BASH_REMATCH[2]}"
    value="${value%"${value##*[![:space:]]}"}"
    if [[ ${#value} -ge 2 && "${value}" == \"*\" ]]; then
      value="${value:1:${#value}-2}"
    elif [[ ${#value} -ge 2 && "${value}" == \'*\' ]]; then
      value="${value:1:${#value}-2}"
    else
      if [[ "${value}" == '#'* ]]; then
        value=""
      fi
      value="${value%%[[:space:]]#*}"
      value="${value%"${value##*[![:space:]]}"}"
    fi
    if (( ${#value} > 512 )); then
      reject_ea_config "ligne ${lineno} : valeur trop longue (512 caracteres maximum)."
      return 0
    fi
    if [[ -n "${seen[${key}]:-}" ]]; then
      reject_ea_config "ligne ${lineno} : le parametre ${key} est defini deux fois."
      return 0
    fi
    seen[${key}]=1
    keys+=("${key}")
    values+=("${value}")
    if (( ${#keys[@]} > 200 )); then
      reject_ea_config "trop de parametres (200 maximum)."
      return 0
    fi
  done <"${EA_CONFIG}"

  if (( ${#keys[@]} == 0 )); then
    return 0
  fi
  if [[ -z "${INI_EXPERT}" ]]; then
    warn "ea-config.yml contient des parametres mais MT5_EXPERT est vide : fichier ignore."
    return 0
  fi

  mkdir -p "${PRESETS_DIR}"
  tmp="$(mktemp "${PRESETS_DIR}/.preset.XXXXXX")"
  if ! {
    printf '\xff\xfe'
    for i in "${!keys[@]}"; do
      printf '%s=%s\r\n' "${keys[i]}" "${values[i]}"
    done | iconv -f UTF-8 -t UTF-16LE
  } >"${tmp}" 2>/dev/null; then
    rm -f "${tmp}"
    reject_ea_config "le fichier doit etre encode en UTF-8."
    return 0
  fi
  mv -f "${tmp}" "${PRESETS_DIR}/${EA_PRESET_NAME}"
  INI_EXPERT_PARAMS="${EA_PRESET_NAME}"
  log "ea-config.yml : ${#keys[@]} parametre(s) appliques a l'EA (${keys[*]})."
}

write_startup_ini() {
  local with_password="$1" tmp
  [[ -d "${MT5_DIR}" ]] || return 0
  tmp="$(mktemp "${MT5_DIR}/.startup.ini.XXXXXX")" || return 1
  chmod 600 "${tmp}" || return 1
  if ! {
    printf '\xff\xfe'
    {
      printf '[Common]\r\n'
      if [[ -n "${INI_LOGIN}" ]]; then
        printf 'Login=%s\r\n' "${INI_LOGIN}"
      fi
      if [[ "${with_password}" == "1" && -n "${MT5_PASSWORD_VALUE}" ]]; then
        printf 'Password=%s\r\n' "${MT5_PASSWORD_VALUE}"
      fi
      if [[ -n "${INI_SERVER}" ]]; then
        printf 'Server=%s\r\n' "${INI_SERVER}"
      fi
      printf 'KeepPrivate=1\r\n'
      printf '[Experts]\r\n'
      printf 'Enabled=1\r\n'
      printf 'AllowLiveTrading=1\r\n'
      printf 'AllowDllImport=0\r\n'
      printf '[StartUp]\r\n'
      if [[ -n "${INI_EXPERT}" ]]; then
        printf 'Expert=%s\r\n' "${INI_EXPERT}"
        if [[ -n "${INI_EXPERT_PARAMS}" ]]; then
          printf 'ExpertParameters=%s\r\n' "${INI_EXPERT_PARAMS}"
        fi
      fi
      if [[ -n "${INI_SYMBOL}" ]]; then
        printf 'Symbol=%s\r\n' "${INI_SYMBOL}"
      fi
      if [[ -n "${INI_PERIOD}" ]]; then
        printf 'Period=%s\r\n' "${INI_PERIOD}"
      fi
    } | iconv -f UTF-8 -t UTF-16LE
  } >"${tmp}" 2>/dev/null; then
    rm -f "${tmp}"
    return 1
  fi
  mv -f "${tmp}" "${STARTUP_INI}"
}

schedule_password_scrub() {
  (
    sleep "${PASSWORD_SCRUB_DELAY}"
    MT5_PASSWORD_VALUE=""
    write_startup_ini 0 || true
  ) &
  HELPER_PIDS+=("$!")
}

decode_utf16_stream() {
  perl -MEncode -e '
    my $label = shift;
    $| = 1;
    binmode(STDIN);
    binmode(STDOUT, ":encoding(UTF-8)");
    local $/ = "\n\0";
    while (my $record = <STDIN>) {
      my $line = decode("UTF-16LE", $record);
      $line =~ s/\x{FEFF}//g;
      $line =~ s/[\r\n]+$//;
      $line =~ s/[[:cntrl:]]/ /g;
      print "[$label] $line\n" if length $line;
    }
  ' "$1"
}

follow_logs() {
  local dir="$1" label="$2" current="" newest first=1 from
  tail_pid=""
  trap '[[ -n "${tail_pid:-}" ]] && kill "${tail_pid}" 2>/dev/null; exit 0' EXIT INT TERM
  while :; do
    newest="$(find "${dir}" -maxdepth 1 -type f -name '*.log' -printf '%T@ %p\n' 2>/dev/null |
      sort -rn | head -n 1 | cut -d' ' -f2-)" || newest=""
    if [[ -n "${newest}" && "${newest}" != "${current}" ]]; then
      if [[ -n "${tail_pid}" ]]; then
        kill "${tail_pid}" 2>/dev/null || true
      fi
      if (( first )); then from='0'; else from='+1'; fi
      tail -n "${from}" -F -- "${newest}" 2>/dev/null > >(decode_utf16_stream "${label}") &
      tail_pid=$!
      current="${newest}"
    fi
    first=0
    sleep 5
  done
}

start_log_followers() {
  mkdir -p "${MT5_DIR}/logs" "${MT5_DIR}/MQL5/Logs"
  follow_logs "${MT5_DIR}/logs" "Terminal" &
  HELPER_PIDS+=("$!")
  follow_logs "${MT5_DIR}/MQL5/Logs" "EA" &
  HELPER_PIDS+=("$!")
}

cleanup() {
  local rc=$? pid
  trap - EXIT
  trap '' INT TERM
  set +e
  MT5_PASSWORD_VALUE=""
  if [[ -f "${STARTUP_INI}" ]]; then
    write_startup_ini 0
  fi
  if [[ -n "${JOB_PID}" ]]; then
    kill "${JOB_PID}" 2>/dev/null
  fi
  if [[ -d "${WINEPREFIX}" ]]; then
    timeout 15 wineserver -k >/dev/null 2>&1
    timeout 15 wineserver -w >/dev/null 2>&1
  fi
  stop_display
  rm -f "${KASM_PASSWD_FILE}"
  for pid in "${HELPER_PIDS[@]}"; do
    kill "${pid}" 2>/dev/null
  done
  log "Arret termine."
  exit "${rc}"
}

on_stop_signal() {
  local i
  trap '' INT TERM
  log "Arret demande : fermeture propre de MetaTrader 5..."
  if terminal_running; then
    setsid -w timeout -k 5 10 wine taskkill /IM terminal64.exe >/dev/null 2>&1 || true
    for ((i = 0; i < STOP_TIMEOUT; i++)); do
      terminal_running || break
      sleep 1
    done
    if terminal_running; then
      warn "MT5 ne s'est pas ferme en ${STOP_TIMEOUT} secondes, arret force."
    else
      log "MetaTrader 5 ferme proprement."
    fi
  fi
  exit 0
}

run_terminal() {
  local terminal mt5_pid rc=0 relaunched=0 waited found
  terminal="$(find_ci "${MT5_DIR}" 'terminal64.exe')" || die "terminal64.exe introuvable dans ${MT5_DIR}."

  load_ea_config
  write_startup_ini 1 ||
    die "Impossible de generer startup.ini (MT5_PASSWORD doit etre encode en UTF-8)."
  start_log_followers

  cd "${MT5_DIR}"
  setsid wine "${terminal}" /portable "/config:${STARTUP_INI_WIN}" >/dev/null 2>&1 &
  mt5_pid=$!

  if [[ -n "${MT5_PASSWORD_VALUE}" ]]; then
    schedule_password_scrub
  fi
  MT5_PASSWORD_VALUE=""

  sleep 3
  if ! kill -0 "${mt5_pid}" 2>/dev/null && ! terminal_running; then
    wait "${mt5_pid}" || rc=$?
    err "MetaTrader 5 s'est arrete immediatement apres son lancement (code ${rc})."
    exit $(( rc == 0 ? 1 : rc ))
  fi

  log "MT5 started"

  wait "${mt5_pid}" || rc=$?

  while :; do
    if terminal_running; then
      sleep 5
      continue
    fi
    found=0
    for ((waited = 0; waited < RESTART_GRACE; waited += 2)); do
      sleep 2
      if terminal_running; then
        found=1
        break
      fi
    done
    (( found )) || break
    relaunched=1
    log "MetaTrader 5 s'est relance de lui-meme (mise a jour automatique probable)."
  done

  if (( relaunched )); then
    err "MetaTrader 5 s'est arrete de maniere inattendue."
    exit 1
  fi
  if (( rc != 0 )); then
    err "MetaTrader 5 s'est arrete de maniere inattendue (code ${rc})."
    exit "${rc}"
  fi
  log "MetaTrader 5 s'est ferme normalement."
  exit 0
}

main() {
  log "MetaTrader 5 pour Pterodactyl"

  if [[ "$(id -u)" == "0" ]]; then
    die "Ce conteneur ne doit pas etre execute en root."
  fi
  if [[ ! -w "${HOME_DIR}" ]]; then
    die "${HOME_DIR} n'est pas accessible en ecriture."
  fi

  validate_environment

  trap cleanup EXIT
  trap on_stop_signal INT TERM

  mkdir -p "${STATE_DIR}" "${EXPERTS_DIR}"
  cd "${HOME_DIR}"

  start_display
  install_mt5
  compile_experts || warn "La compilation automatique a rencontre un probleme, demarrage du terminal quand meme."
  run_terminal
}

main "$@"
