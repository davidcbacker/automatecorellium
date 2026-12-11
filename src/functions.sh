#!/bin/bash
#
# Define reusable functions for CI

check_env_vars()
{
  if [ -z "${CORELLIUM_API_ENDPOINT}" ]; then
    throw_error 'CORELLIUM_API_ENDPOINT unset or empty.'
  elif [ -z "${CORELLIUM_API_TOKEN}" ]; then
    throw_error 'CORELLIUM_API_TOKEN unset or empty.'
  fi
}

log_info()
{
  MAKE_CONSOLE_BLUE="$(tput setaf 4)"
  MAKE_CONSOLE_NORMAL="$(tput sgr0)"
  local FRIENDLY_DATE
  FRIENDLY_DATE="$(date +'%Y-%m-%dT%H:%M:%S')"
  if [ "$#" -gt 0 ]; then
    for arg in "$@"; do
      printf '%s[+] %s INFO: %s\n%s' \
        "${MAKE_CONSOLE_BLUE}" \
        "${FRIENDLY_DATE}" \
        "${arg}" \
        "${MAKE_CONSOLE_NORMAL}"
    done
  else
    throw_error 'No argument supplied to log_info.'
  fi
}

log_error()
{
  MAKE_CONSOLE_RED="$(tput setaf 1)"
  MAKE_CONSOLE_NORMAL="$(tput sgr0)"
  local FRIENDLY_DATE
  FRIENDLY_DATE="$(date +'%Y-%m-%dT%H:%M:%S')"
  if [ "$#" -gt 0 ]; then
    for arg in "$@"; do
      printf '%s[!] %s  ERR: %s\n%s' \
        "${MAKE_CONSOLE_RED}" \
        "${FRIENDLY_DATE}" \
        "${arg}" \
        "${MAKE_CONSOLE_NORMAL}" \
        >&2
    done
  else
    printf '%s[!] %s  ERR: No argument supplied to log_error.\n%s' \
      "${MAKE_CONSOLE_RED}" \
      "${FRIENDLY_DATE}" \
      "${MAKE_CONSOLE_NORMAL}" \
      >&2
  fi
}

throw_error()
{
  local ERROR_MESSAGE="${1:?}"
  log_error "${ERROR_MESSAGE}"
  exit 1
}

log_warn()
{
  MAKE_CONSOLE_CYAN="$(tput bold && tput setaf 6)"
  MAKE_CONSOLE_NORMAL="$(tput sgr0)"
  local FRIENDLY_DATE
  FRIENDLY_DATE="$(date +'%Y-%m-%dT%H:%M:%S')"
  if [ "$#" -gt 0 ]; then
    for arg in "$@"; do
      printf '%s[!] %s WARN: %s\n%s' \
        "${MAKE_CONSOLE_CYAN}" \
        "${FRIENDLY_DATE}" \
        "${arg}" \
        "${MAKE_CONSOLE_NORMAL}" \
        >&2
    done
  else
    throw_error 'No argument supplied to log_warn'
  fi
}

does_instance_exist()
{
  local INSTANCE_ID="${1:?}"
  if corellium instance get --instance "${INSTANCE_ID}" 2> /dev/null |
    jq -e --arg id "${INSTANCE_ID}" 'select(.id == $id)' > /dev/null; then
    return 0
  else
    log_warn "Instance ${INSTANCE_ID} does not exist."
    return 1
  fi
}

is_instance_on()
{
  local INSTANCE_ID="${1:?}"
  local INSTANCE_STATE_ON='on'
  if corellium instance get --instance "${INSTANCE_ID}" 2> /dev/null |
    jq -e --arg state_on "${INSTANCE_STATE_ON}" 'select(.state == $state_on)' > /dev/null; then
    return 0
  else
    log_warn "Instance ${INSTANCE_ID} is not ${INSTANCE_STATE_ON}."
    return 1
  fi
}

get_available_cores()
{
  local PROJECT_ID="${1:?}"
  local GET_PROJECTS_RESPONSE_JSON AVAILABLE_PROJECT_CORES
  GET_PROJECTS_RESPONSE_JSON="$(corellium project list)" || {
    log_error "Failed to get projects list."
    return
  }

  echo "${GET_PROJECTS_RESPONSE_JSON}" |
    jq -e --arg id "${PROJECT_ID}" 'any(.[]; .id == $id)' > /dev/null ||
    throw_error "Project ${PROJECT_ID} does not exist."

  AVAILABLE_PROJECT_CORES="$(echo "${GET_PROJECTS_RESPONSE_JSON}" |
    jq --arg project_id "${PROJECT_ID}" \
      '.[] | select(.id == $project_id) | .quotas.cores - .quotasUsed.cores')"
  echo "${AVAILABLE_PROJECT_CORES}"
}

wait_until_available_cores()
{
  local PROJECT_ID="${1:?}"
  local REQUIRED_CORES="${2:-6}"
  local WAIT_CORES_SLEEP_TIME_SECONDS='15'
  [ -z "${PROJECT_ID}" ] && {
    throw_error 'Project ID must be set.'
  }
  log_info "Waiting until ${REQUIRED_CORES} CPU cores are available."
  local AVAILABLE_CORES
  AVAILABLE_CORES="$(get_available_cores "${PROJECT_ID}")"
  while [ "${AVAILABLE_CORES:-0}" -lt "${REQUIRED_CORES}" ]; do
    log_warn "Only ${AVAILABLE_CORES} CPU cores are available."
    sleep "${WAIT_CORES_SLEEP_TIME_SECONDS}"
    AVAILABLE_CORES="$(get_available_cores "${PROJECT_ID}")"
  done
  log_info "${AVAILABLE_CORES} CPU cores are available."
}

create_instance()
{
  local HARDWARE_FLAVOR="${1:?}"
  local FIRMWARE_VERSION="${2:?}"
  local FIRMWARE_BUILD="${3:?}"
  local PROJECT_ID="${4:?}"
  check_env_vars
  local NEW_INSTANCE_NAME NEW_INSTANCE_NAME_PREFIX
  if [ -n "${5:-}" ]; then
    NEW_INSTANCE_NAME_PREFIX="$5"
  else
    NEW_INSTANCE_NAME_PREFIX="Corellium Automation"
  fi
  NEW_INSTANCE_NAME="${NEW_INSTANCE_NAME_PREFIX} $(date '+%Y%m%d-%H%M%S')"

  if [ "${HARDWARE_FLAVOR}" = 'ranchu' ]; then
    CREATE_INSTANCE_REQUEST_DATA=$(
      cat << EOF
{
  "projectId": "${PROJECT_ID}",
  "name": "${NEW_INSTANCE_NAME}",
  "flavor": "${HARDWARE_FLAVOR}",
  "osVersion": "${FIRMWARE_VERSION}",
  "osBuild": "${FIRMWARE_BUILD}",
  "bootOptions": {"cores": 4,"ram": 4096}
}
EOF
    )
  else
    CREATE_INSTANCE_REQUEST_DATA=$(
      cat << EOF
{
  "projectId": "${PROJECT_ID}",
  "name": "${NEW_INSTANCE_NAME}",
  "flavor": "${HARDWARE_FLAVOR}",
  "osVersion": "${FIRMWARE_VERSION}",
  "osBuild": "${FIRMWARE_BUILD}",
  "sbs": true
}
EOF
    )
  fi

  CREATE_INSTANCE_RESPONSE_JSON="$(curl --silent -X POST "${CORELLIUM_API_ENDPOINT}/api/v3/instances" \
    -H "Accept: application/json" \
    -H "Authorization: Bearer ${CORELLIUM_API_TOKEN}" \
    -H "Content-Type: application/json" \
    -d "${CREATE_INSTANCE_REQUEST_DATA}")" || {
    echo "${CREATE_INSTANCE_REQUEST_DATA}" >&2
    throw_error "Failed to create new instance in project ${PROJECT_ID}."
  }

  CREATED_INSTANCE_ID="$(echo "${CREATE_INSTANCE_RESPONSE_JSON}" | jq -r .id)" ||
    throw_error "Response does not contain a new instance ID: $(echo "${CREATE_INSTANCE_RESPONSE_JSON}" | jq -r .error)"
  [ "${CREATED_INSTANCE_ID}" = 'null' ] &&
    throw_error "Response contains null instance ID: $(echo "${CREATE_INSTANCE_RESPONSE_JSON}" | jq -r .error)"

  echo "${CREATED_INSTANCE_ID}"
}

create_generic_android_instance()
{
  local ANDROID_VERSION="${1:?}"
  local PROJECT_ID="${2:?}"
  local NAME_PREFIX="${3:-}"
  local FIRMWARE_VERSION FIRMWARE_BUILD
  case "${ANDROID_VERSION}" in
    '16' | '16.0.0')
      FIRMWARE_VERSION='16.0.0'
      FIRMWARE_BUILD='r2 userdebug'
      ;;
    '15' | '15.0.0')
      FIRMWARE_VERSION='15.0.0'
      FIRMWARE_BUILD='r36 userdebug'
      ;;
    '14' | '14.0.0')
      FIRMWARE_VERSION='14.0.0'
      FIRMWARE_BUILD='r75 userdebug'
      ;;
    '13' | '13.0.0')
      FIRMWARE_VERSION='13.0.0'
      FIRMWARE_BUILD='r84 userdebug'
      ;;
    '12' | '12.0.0')
      FIRMWARE_VERSION='12.0.0'
      FIRMWARE_BUILD='r26 userdebug'
      ;;
    '11' | '11.0.0')
      FIRMWARE_VERSION='11.0.0'
      FIRMWARE_BUILD='r25 userdebug'
      ;;
    '10' | '10.0.0')
      FIRMWARE_VERSION='10.0.0'
      FIRMWARE_BUILD='r47 userdebug'
      ;;
    '9' | '9.0.0')
      FIRMWARE_VERSION='9.0.0'
      FIRMWARE_BUILD='r30 userdebug'
      ;;
    '8.1' | '8.1.0')
      FIRMWARE_VERSION='8.1.0'
      FIRMWARE_BUILD='r60 userdebug'
      ;;
    '7.1.2')
      FIRMWARE_VERSION='7.1.2'
      FIRMWARE_BUILD='r36 userdebug'
      ;;
    *)
      log_error "Unsupported Android version '${ANDROID_VERSION}'."
      exit 1
      ;;
  esac
  create_instance 'ranchu' "${FIRMWARE_VERSION}" "${FIRMWARE_BUILD}" "${PROJECT_ID}" "${NAME_PREFIX}"
}

delete_instance()
{
  local INSTANCE_ID="${1:?}"
  does_instance_exist "${INSTANCE_ID}" || {
    log_info "Instance ${INSTANCE_ID} does not exist, so nothing to delete."
    return
  }
  log_info "Deleting instance ${INSTANCE_ID}."
  corellium instance delete "${INSTANCE_ID}" > /dev/null ||
    throw_error "Failed to delete instance ${INSTANCE_ID}."
}

start_instance()
{
  local INSTANCE_ID="${1:?}"
  local INSTANCE_STATUS_ON='on'
  local INSTANCE_STATUS_CREATING='creating'
  does_instance_exist "${INSTANCE_ID}" || exit 1
  case "$(get_instance_status "${INSTANCE_ID}")" in
    "${INSTANCE_STATUS_ON}")
      log_info "Instance ${INSTANCE_ID} is already ${INSTANCE_STATUS_ON}."
      ;;
    "${INSTANCE_STATUS_CREATING}")
      log_info "Instance ${INSTANCE_ID} is ${INSTANCE_STATUS_CREATING}. Waiting for ${INSTANCE_STATUS_ON} state."
      wait_for_instance_status "${INSTANCE_ID}" "${INSTANCE_STATUS_ON}"
      log_info "Instance ${INSTANCE_ID} is ${INSTANCE_STATUS_ON}."
      ;;
    '')
      throw_error "Failed to get status for instance ${INSTANCE_ID}."
      ;;
    *)
      log_info "Starting instance ${INSTANCE_ID}."
      corellium instance start "${INSTANCE_ID}" --wait > /dev/null
      log_info "Instance ${INSTANCE_ID} is ${INSTANCE_STATUS_ON}."
      ;;
  esac
}

stop_instance()
{
  local INSTANCE_ID="${1:?}"
  local INSTANCE_STATUS_OFF='off'
  local INSTANCE_STATUS_ON='on'
  local INSTANCE_STATUS_CREATING='creating'
  does_instance_exist "${INSTANCE_ID}" || exit 1
  case "$(get_instance_status "${INSTANCE_ID}")" in
    "${INSTANCE_STATUS_OFF}")
      log_info "Instance ${INSTANCE_ID} is already ${INSTANCE_STATUS_OFF}."
      ;;
    "${INSTANCE_STATUS_CREATING}")
      log_info "Instance ${INSTANCE_ID} is ${INSTANCE_STATUS_CREATING}. Waiting for ${INSTANCE_STATUS_ON} state."
      wait_for_instance_status "${INSTANCE_ID}" "${INSTANCE_STATUS_ON}"
      log_info "Instance ${INSTANCE_ID} is ${INSTANCE_STATUS_ON}."
      log_info "Stopping instance ${INSTANCE_ID}."
      corellium instance stop "${INSTANCE_ID}" --wait > /dev/null
      log_info "Instance ${INSTANCE_ID} is ${INSTANCE_STATUS_OFF}."
      ;;
    '')
      throw_error "Failed to get status for instance ${INSTANCE_ID}."
      ;;
    *)
      log_info "Stopping instance ${INSTANCE_ID}."
      corellium instance stop "${INSTANCE_ID}" --wait > /dev/null
      log_info "Instance ${INSTANCE_ID} is ${INSTANCE_STATUS_OFF}."
      ;;
  esac
}

soft_stop_instance()
{
  local INSTANCE_ID="${1:?}"
  local INSTANCE_STATUS_OFF='off'
  does_instance_exist "${INSTANCE_ID}" || exit 1
  case "$(get_instance_status "${INSTANCE_ID}")" in
    "${INSTANCE_STATUS_OFF}")
      log_info "Instance ${INSTANCE_ID} is already ${INSTANCE_STATUS_OFF}."
      ;;
    '')
      throw_error "Failed to get status for instance ${INSTANCE_ID}."
      ;;
    *)
      log_info "Stopping instance ${INSTANCE_ID}."
      check_env_vars
      curl --silent -X POST "${CORELLIUM_API_ENDPOINT}/api/v3/instances/${INSTANCE_ID}/stop" \
        -H "Accept: application/json" \
        -H "Authorization: Bearer ${CORELLIUM_API_TOKEN}" \
        -H "Content-Type: application/json" \
        -d '{"soft":true}'
      log_info "Soft stopped instance ${INSTANCE_ID}. Waiting for ${INSTANCE_STATUS_OFF} state."
      wait_for_instance_status "${INSTANCE_ID}" "${INSTANCE_STATUS_OFF}"
      log_info "Instance ${INSTANCE_ID} is ${INSTANCE_STATUS_OFF}."
      ;;
  esac
}

restore_snapshot()
{
  local SNAPSHOT_ID="${1:?}"
  INSTANCE_ID="$(get_instance_id_from_snapshot_id "${SNAPSHOT_ID}")"
  log_info "Restoring snapshot ${SNAPSHOT_ID} on instance ${INSTANCE_ID}"
  curl --insecure -X POST "${CORELLIUM_API_ENDPOINT}/api/v3/instances/${INSTANCE_ID}/snapshots/${SNAPSHOT_ID}/restore" \
    -H "Authorization: Bearer ${CORELLIUM_API_TOKEN}"
}

get_instance_id_from_snapshot_id()
{
  local SNAPSHOT_ID="${1:?}"
  GET_SNAPSHOT_RESPONSE_JSON="$(curl "${CORELLIUM_API_ENDPOINT}/api/v3/snapshots/${SNAPSHOT_ID}" \
    -H "Authorization: Bearer ${CORELLIUM_API_TOKEN}")"
  echo "${GET_SNAPSHOT_RESPONSE_JSON}" | jq '.' > /dev/null 2>&1 || {
    echo "${GET_SNAPSHOT_RESPONSE_JSON}"
    log_error 'Failed to parse JSON response.'
    exit 1
  }
  INSTANCE_ID_FROM_SNAPSHOT="$(echo "${GET_SNAPSHOT_RESPONSE_JSON}" | jq -r '.instance')" || {
    echo "${GET_SNAPSHOT_RESPONSE_JSON}"
    log_error 'Failed to find instance ID in JSON response.'
    exit 1
  }
  if [ -z "${INSTANCE_ID_FROM_SNAPSHOT}" ] || [ "${INSTANCE_ID_FROM_SNAPSHOT}" = 'null' ]; then
    echo "${GET_SNAPSHOT_RESPONSE_JSON}"
    log_error 'Instance ID from JSON response is empty or null'.
    exit 1
  fi
  echo "${INSTANCE_ID_FROM_SNAPSHOT}"
}

get_instance_json()
{
  local INSTANCE_ID="${1:?}"
  local GET_INSTANCE_RESPONSE_JSON
  GET_INSTANCE_RESPONSE_JSON="$(corellium instance get --instance "${INSTANCE_ID}")" || {
    log_error "Failed to get details for instance ${INSTANCE_ID}."
    log_warn 'Retrying get instance details request.'
    GET_INSTANCE_RESPONSE_JSON="$(corellium instance get --instance "${INSTANCE_ID}")" ||
      throw_error "Failed again to get details for instance ${INSTANCE_ID}."
  }

  echo "${GET_INSTANCE_RESPONSE_JSON}" | jq '.' > /dev/null 2>&1 ||
    throw_error "Failed to parse JSON response: ${GET_INSTANCE_RESPONSE_JSON}"

  echo "${GET_INSTANCE_RESPONSE_JSON}"
}

get_instance_status()
{
  local INSTANCE_ID="${1:?}"
  local GET_INSTANCE_JSON INSTANCE_STATE
  GET_INSTANCE_JSON="$(get_instance_json "${INSTANCE_ID}")"
  INSTANCE_STATE="$(echo "${GET_INSTANCE_JSON}" | jq -r '.state')" ||
    throw_error "Failed to parse get details JSON response for instance ${INSTANCE_ID}."
  echo "${INSTANCE_STATE}"
}

get_instance_services_ip()
{
  local INSTANCE_ID="${1:?}"
  local GET_INSTANCE_JSON INSTANCE_SERVICES_IP
  GET_INSTANCE_JSON="$(get_instance_json "${INSTANCE_ID}")"
  INSTANCE_SERVICES_IP="$(echo "${GET_INSTANCE_JSON}" | jq -r '.serviceIp')" ||
    throw_error "Failed to parse get details JSON response for instance ${INSTANCE_ID}."
  if [ -z "${INSTANCE_SERVICES_IP}" ] || [ "${INSTANCE_SERVICES_IP}" = 'null' ]; then
    throw_error "Blank services IP for instance ${INSTANCE_ID}."
  fi
  echo "${INSTANCE_SERVICES_IP}"
}

get_instance_udid()
{
  local INSTANCE_ID="${1:?}"
  local GET_INSTANCE_JSON INSTANCE_UDID
  GET_INSTANCE_JSON="$(get_instance_json "${INSTANCE_ID}")"
  INSTANCE_UDID="$(echo "${GET_INSTANCE_JSON}" | jq -r '.bootOptions.udid')" ||
    throw_error "Failed to parse get details JSON response for instance ${INSTANCE_ID}."
  echo "${INSTANCE_UDID}"
}

get_instance_flavor()
{
  local INSTANCE_ID="${1:?}"
  local GET_INSTANCE_RESPONSE_JSON INSTANCE_FLAVOR
  GET_INSTANCE_JSON="$(get_instance_json "${INSTANCE_ID}")"
  INSTANCE_FLAVOR="$(echo "${GET_INSTANCE_JSON}" | jq -r '.flavor')" ||
    throw_error "Failed to find flavor from GET JSON response for instance ${INSTANCE_ID}."
  echo "${INSTANCE_FLAVOR}"
}

is_instance_panicked()
{
  local INSTANCE_ID="${1:?}"
  local GET_INSTANCE_JSON
  GET_INSTANCE_JSON="$(get_instance_json "${INSTANCE_ID}")"
  INSTANCE_PANICKED_STATUS="$(echo "${GET_INSTANCE_JSON}" | jq -r '.panicked')" ||
    throw_error "Failed to find panicked status from GET JSON response for instance ${INSTANCE_ID}."
  if [ "${INSTANCE_PANICKED_STATUS}" = 'true' ]; then
    return 0
  elif [ "${INSTANCE_PANICKED_STATUS}" = 'false' ]; then
    return 1
  else
    throw_error "Unexpected instance panicked status '${INSTANCE_PANICKED_STATUS}' was found."
  fi
}

is_agent_ready()
{
  local INSTANCE_ID="${1:?}"
  local PROJECT_ID="${2:?}"
  local AGENT_READY_JSON_RESPONSE AGENT_READY_STATUS
  AGENT_READY_JSON_RESPONSE="$(corellium ready --instance "${INSTANCE_ID}" --project "${PROJECT_ID}" 2> /dev/null)" || {
    return 1 # corellium ready exits with nonzero status if agent isn't ready
  }
  AGENT_READY_STATUS="$(echo "${AGENT_READY_JSON_RESPONSE}" | jq -r '.ready')" ||
    throw_error 'Failed to parse agent ready JSON response.'
  if [ "${AGENT_READY_STATUS}" = 'true' ]; then
    return 0
  else
    return 1
  fi
}

wait_until_agent_ready()
{
  local INSTANCE_ID="${1:?}"
  local AGENT_READY_SLEEP_TIME='5'
  local INSTANCE_STATUS_ON='on'
  local PROJECT_ID INSTANCE_STATUS
  PROJECT_ID="$(get_project_from_instance_id "${INSTANCE_ID}")"
  log_info 'Waiting until virtual device agent is ready.'
  while ! is_agent_ready "${INSTANCE_ID}" "${PROJECT_ID}"; do
    INSTANCE_STATUS="$(get_instance_status "${INSTANCE_ID}")"
    case "${INSTANCE_STATUS}" in
      '')
        log_warn "Failed to get instance status while waiting until agent ready."
        ;;
      "${INSTANCE_STATUS_ON}") ;;
      *)
        log_info "Instance is ${INSTANCE_STATUS} not ${INSTANCE_STATUS_ON}."
        exit 1
        ;;
    esac
    is_instance_panicked "${INSTANCE_ID}" && {
      throw_error "Instance ${INSTANCE_ID} is in a panicked state."
    }
    sleep "${AGENT_READY_SLEEP_TIME}"
  done
  log_info 'Virtual device agent is ready.'
}

kill_app()
{
  check_env_vars
  local INSTANCE_ID="${1:?}"
  local APP_BUNDLE_ID="${2:?}"
  if [ "$(is_app_running "${INSTANCE_ID}" "${APP_BUNDLE_ID}")" = 'true' ]; then
    log_info "Killing running app ${APP_BUNDLE_ID}."
    curl --silent -X POST \
      "${CORELLIUM_API_ENDPOINT}/api/v3/instances/${INSTANCE_ID}/agent/v1/app/apps/${APP_BUNDLE_ID}/kill" \
      -H "Accept: application/json" \
      -H "Authorization: Bearer ${CORELLIUM_API_TOKEN}" ||
      throw_error "Failed to kill app ${APP_BUNDLE_ID}."
  fi
}

get_project_from_instance_id()
{
  local INSTANCE_ID="${1:?}"
  corellium instance get --instance "${INSTANCE_ID}" | jq -r '.project'
}

get_projects_list()
{
  corellium project list | jq -r '.[].id'
}

install_app_from_url()
{
  local INSTANCE_ID="${1:?}"
  local APP_URL="${2:?}"
  local MINIMUM_FILE_SIZE_IN_KIB='32'
  local PROJECT_ID APP_FILENAME DOWNLOADED_FILE_SIZE_IN_KIB
  PROJECT_ID="$(get_project_from_instance_id "${INSTANCE_ID}")"
  APP_FILENAME="$(basename "${APP_URL}")"
  log_info "Downloading ${APP_FILENAME}."
  curl --silent --output "${APP_FILENAME}" "${APP_URL}" ||
    throw_error "Failed to download app ${APP_FILENAME}."
  log_info "Downloaded ${APP_FILENAME}."
  log_info 'Checking download size.'
  DOWNLOADED_FILE_SIZE_IN_KIB="$(du -k "${APP_FILENAME}" | cut -f1)"
  [ "${DOWNLOADED_FILE_SIZE_IN_KIB}" -lt "${MINIMUM_FILE_SIZE_IN_KIB}" ] && {
    throw_error "Downloaded ${DOWNLOADED_FILE_SIZE_IN_KIB} KiB, below the minimum of ${MINIMUM_FILE_SIZE_IN_KIB} KiB."
  }
  log_info "Size on disk is ${DOWNLOADED_FILE_SIZE_IN_KIB} KiB."
  log_info "Installing ${APP_FILENAME}."
  corellium apps install \
    --instance "${INSTANCE_ID}" \
    --project "${PROJECT_ID}" \
    --app "${APP_FILENAME}" > /dev/null ||
    throw_error "Failed to install app ${APP_FILENAME}."
  log_info "Installed ${APP_FILENAME}."
}

launch_app()
{
  local INSTANCE_ID="${1:?}"
  local APP_BUNDLE_ID="${2:?}"
  local PROJECT_ID
  PROJECT_ID="$(get_project_from_instance_id "${INSTANCE_ID}")"
  kill_app "${INSTANCE_ID}" "${APP_BUNDLE_ID}"
  log_info "Launching app ${APP_BUNDLE_ID}."
  corellium apps open \
    --instance "${INSTANCE_ID}" \
    --project "${PROJECT_ID}" \
    --bundle "${APP_BUNDLE_ID}" > /dev/null || {
    log_warn "Failed to launch app ${APP_BUNDLE_ID}. Retrying."
    corellium apps open \
      --instance "${INSTANCE_ID}" \
      --project "${PROJECT_ID}" \
      --bundle "${APP_BUNDLE_ID}" > /dev/null ||
      throw_error "Failed to launch app ${APP_BUNDLE_ID}."
  }
  log_info "Launched app ${APP_BUNDLE_ID}."
}

unlock_instance()
{
  local INSTANCE_ID="${1:?}"
  log_info "Unlocking instance ${INSTANCE_ID}."
  corellium instance unlock --instance "${INSTANCE_ID}" > /dev/null
  log_info "Unlocked instance ${INSTANCE_ID}."
}

is_app_running()
{
  local INSTANCE_ID="${1:?}"
  local APP_BUNDLE_ID="${2:?}"
  local PROJECT_ID
  PROJECT_ID="$(get_project_from_instance_id "${INSTANCE_ID}")"
  corellium apps --project "${PROJECT_ID}" --instance "${INSTANCE_ID}" |
    jq -r --arg id "${APP_BUNDLE_ID}" '.[] | select(.bundleID == $id) | .running'
}

delete_unauthorized_devices()
{
  if [[ -z "${AUTHORIZED_INSTANCES}" ]]; then
    log_info "Error: AUTHORIZED_INSTANCES is empty or unset."
    return 1
  fi

  local INSTANCES_TO_KEEP=()
  while IFS= read -r line; do
    INSTANCES_TO_KEEP+=("$(echo "${line}" | tr -d '\r\n')")
  done <<< "${AUTHORIZED_INSTANCES}"

  local CORELLIUM_DEVICES_JSON ALL_EXISTING_DEVICES
  CORELLIUM_DEVICES_JSON="$(corellium list)" ||
    throw_error 'Failed to get device list.'
  # disable lint check since all values are assumed to be UUIDs
  #shellcheck disable=SC2207
  ALL_EXISTING_DEVICES=($(echo "${CORELLIUM_DEVICES_JSON}" | jq -r '.[].id')) ||
    throw_error 'Failed to parse device list.'

  [[ ${#ALL_EXISTING_DEVICES[@]} -eq 0 ]] && {
    log_info "No devices exist, so nothing to delete."
    return
  }
  log_info "Found ${#ALL_EXISTING_DEVICES[@]} devices."

  local UNAUTHORIZED_DEVICES=()
  local IS_DEVICE_AUTHORIZED
  for EXISTING_DEVICE in "${ALL_EXISTING_DEVICES[@]}"; do
    IS_DEVICE_AUTHORIZED='false'
    for AUTHORIZED_DEVICE in "${INSTANCES_TO_KEEP[@]}"; do
      if [ "${EXISTING_DEVICE}" = "${AUTHORIZED_DEVICE}" ]; then
        IS_DEVICE_AUTHORIZED='true'
        break
      fi
    done
    if [ "${IS_DEVICE_AUTHORIZED}" = 'true' ]; then
      log_info "Device ${EXISTING_DEVICE} is authorized."
    else
      log_info "Device ${EXISTING_DEVICE} is unauthorized."
      UNAUTHORIZED_DEVICES+=("${EXISTING_DEVICE}")
    fi
  done

  [[ ${#UNAUTHORIZED_DEVICES[@]} -eq 0 ]] && {
    log_info "All devices are authorized, so nothing to delete."
    return
  }

  log_info "Deleting ${#UNAUTHORIZED_DEVICES[@]} unauthorized devices."
  for DEVICE_TO_DELETE in "${UNAUTHORIZED_DEVICES[@]}"; do
    delete_instance "${DEVICE_TO_DELETE}"
  done
  log_info "Deleted unauthorized devices."
}

start_demo_instances()
{
  local INSTANCE_START_SLEEP_TIME='30'
  local THIS_INSTANCE_TO_START
  local INSTANCES_TO_START=()
  while IFS= read -r line; do
    THIS_INSTANCE_TO_START="$(echo "${line}" | tr -d '\r\n')"
    if [ -n "${THIS_INSTANCE_TO_START}" ]; then
      INSTANCES_TO_START+=("${THIS_INSTANCE_TO_START}")
    fi
  done <<< "${START_INSTANCES}"
  for INSTANCE_ID in "${INSTANCES_TO_START[@]}"; do
    start_instance "${INSTANCE_ID}"
    sleep "${INSTANCE_START_SLEEP_TIME}"
  done
}

stop_demo_instances()
{
  local THIS_INSTANCE_TO_STOP
  local INSTANCES_TO_STOP=()
  while IFS= read -r line; do
    THIS_INSTANCE_TO_STOP="$(echo "${line}" | tr -d '\r\n')"
    if [ -n "${THIS_INSTANCE_TO_STOP}" ]; then
      INSTANCES_TO_STOP+=("${THIS_INSTANCE_TO_STOP}")
    fi
  done <<< "${STOP_INSTANCES}"
  for INSTANCE_ID in "${INSTANCES_TO_STOP[@]}"; do
    stop_instance "${INSTANCE_ID}" || true
  done
}

restore_demo_instance_snapshots()
{
  local SNAPSHOT_RESTORE_SLEEP_TIME='90'
  local THIS_SNAPSHOT_TO_RESTORE
  local SNAPSHOTS_TO_RESTORE=()
  while IFS= read -r line; do
    THIS_SNAPSHOT_TO_RESTORE="$(echo "${line}" | tr -d '\r\n')"
    if [ -n "${THIS_SNAPSHOT_TO_RESTORE}" ]; then
      SNAPSHOTS_TO_RESTORE+=("${THIS_SNAPSHOT_TO_RESTORE}")
    fi
  done <<< "${RESTORE_SNAPSHOTS}"
  for SNAPSHOT_ID in "${SNAPSHOTS_TO_RESTORE[@]}"; do
    restore_snapshot "${SNAPSHOT_ID}"
    sleep "${SNAPSHOT_RESTORE_SLEEP_TIME}"
  done
}

download_file_to_local_path()
{
  local INSTANCE_ID="${1:?}"
  local FILE_DOWNLOAD_PATH="${2:?}"
  local LOCAL_SAVE_PATH="${3:?}"
  # replace '/' with '%2F' using parameter expansion
  local encoded_download_path="${FILE_DOWNLOAD_PATH//\//%2F}"

  curl --silent -X GET \
    "${CORELLIUM_API_ENDPOINT}/api/v3/instances/${INSTANCE_ID}/agent/v1/file/device/${encoded_download_path}" \
    -H "Accept: application/octet-stream" \
    -H "Authorization: Bearer ${CORELLIUM_API_TOKEN}" \
    -o "${LOCAL_SAVE_PATH}"
}

# Upload a file to the Corellium server and print the image ID to stdout
upload_image_from_local_path()
{
  local INSTANCE_ID="${1:?}"
  local LOCAL_FILE_PATH="${2:?}"
  local IMAGE_TYPE="${3:?}"
  local PROJECT_ID IMAGE_NAME
  PROJECT_ID="$(get_project_from_instance_id "${INSTANCE_ID}")"
  IMAGE_NAME="$(basename "${LOCAL_FILE_PATH}")"
  local IMAGE_ENCODING='plain'

  # return the created image ID
  local create_image_response
  create_image_response="$(corellium image create \
    --project "${PROJECT_ID}" \
    --instance "${INSTANCE_ID}" \
    "${IMAGE_NAME}" "${IMAGE_TYPE}" "${IMAGE_ENCODING}" "${LOCAL_FILE_PATH}")" ||
    throw_error "Failed to upload image for ${LOCAL_FILE_PATH}."

  echo "${create_image_response}" | jq -r '.[0].id' || {
    throw_error 'Failed to parse JSON repsonse for image ID.'
  }
}

save_vpn_config_to_local_path()
{
  local INSTANCE_ID="${1:?}"
  local VPN_CONFIG_DOWNLOAD_PATH="${2:?}"
  local PROJECT_ID
  PROJECT_ID="$(get_project_from_instance_id "${INSTANCE_ID}")"
  log_info "Saving ovpn profile to ${VPN_CONFIG_DOWNLOAD_PATH}."
  corellium project vpnConfig --project "${PROJECT_ID}" --path "${VPN_CONFIG_DOWNLOAD_PATH}"
  log_info "Saved ovpn profile to ${VPN_CONFIG_DOWNLOAD_PATH}."
}

wait_for_instance_status()
{
  local INSTANCE_ID="${1:?}"
  local TARGET_INSTANCE_STATUS="${2:?}"
  local SLEEP_TIME_DEFAULT='2'
  local INSTANCE_ERROR_STATUS='error'
  local INSTANCE_PAUSED_STATUS='paused'
  local INSTANCE_FAILURE_STATUS

  case "${TARGET_INSTANCE_STATUS}" in
    '')
      throw_error 'TARGET_INSTANCE_STATUS parameter cannot be empty.'
      ;;
    'off')
      INSTANCE_FAILURE_STATUS='on'
      ;;
    'on')
      INSTANCE_FAILURE_STATUS='off'
      ;;
    *)
      throw_error 'Unknown target instance status.'
      ;;
  esac

  local CURRENT_INSTANCE_STATUS
  CURRENT_INSTANCE_STATUS="$(get_instance_status "${INSTANCE_ID}")"
  while [ "${CURRENT_INSTANCE_STATUS}" != "${TARGET_INSTANCE_STATUS}" ]; do
    case "${CURRENT_INSTANCE_STATUS}" in
      '')
        log_warn "Failed to get instance status. Checking again in ${SLEEP_TIME_DEFAULT} seconds."
        ;;
      "${INSTANCE_FAILURE_STATUS}")
        throw_error "Target is ${TARGET_INSTANCE_STATUS}, but current status is ${CURRENT_INSTANCE_STATUS}."
        ;;
      "${INSTANCE_ERROR_STATUS}" | "${INSTANCE_PAUSED_STATUS}")
        throw_error "Instance is in ${CURRENT_INSTANCE_STATUS} status."
        ;;
      *) ;;
    esac
    sleep "${SLEEP_TIME_DEFAULT}"
    CURRENT_INSTANCE_STATUS="$(get_instance_status "${INSTANCE_ID}")"
  done
}

install_openvpn_dependencies()
{
  log_info 'Installing openvpn.'
  sudo apt-get -qq update
  sudo apt-get -qq install --assume-yes --no-install-recommends openvpn
  if command -v openvpn > /dev/null; then
    log_info 'Installed openvpn.'
  else
    throw_error 'Failed to install openvpn dependency'
  fi
}

ensure_adb_dependency()
{
  command -v adb > /dev/null || {
    [ "$(uname -s)" = 'Darwin' ] && {
      throw_error 'Cannot find adb dependency in PATH.'
    }
    log_info 'Installing adb dependency.'
    sudo apt-get -qq update
    sudo apt-get -qq install adb
    if command -v adb > /dev/null; then
      log_info 'Installed adb dependency.'
    else
      throw_error 'Failed to install adb dependency.'
    fi
  }
}

install_usbfluxd_and_dependencies()
{
  [ "$(uname -s)" = 'Darwin' ] && {
    if [ -d '/Applications/USBFlux.app/Contents/Resources' ]; then
      return
    else
      throw_error "Please install the USBFlux application from the Corellium virtual device's Connect tab."
    fi
  }

  command -v git > /dev/null ||
    throw_error 'Unable to find git in PATH.'

  local USBFLUXD_APT_DEPS=(
    avahi-daemon
    build-essential
    git
    libimobiledevice-utils
    libtool
    pkg-config
    python3-dev
    usbmuxd
  )

  case "$(uname -m)" in
    amd64 | x86_64 | aarch64 | arm64)
      USBFLUXD_APT_DEPS+=('libimobiledevice-1.0-6')
      ;;
    *)
      throw_error "Unknown architecture '$(uname -m)'."
      ;;
  esac

  local USBFLUXD_COMPILE_DEP_URLS=(
    'https://github.com/libimobiledevice/libplist'
    'https://github.com/corellium/usbfluxd'
  )

  local USBFLUXD_EXPECTED_BINARIES=(
    usbfluxd
    usbfluxctl
  )

  log_info 'Installing usbfluxd and dependencies.'
  sudo apt-get -qq update
  sudo apt-get -qq install --assume-yes --no-install-recommends "${USBFLUXD_APT_DEPS[@]}"
  local COMPILE_TEMP_DIR COMPILE_DEP_NAME
  COMPILE_TEMP_DIR="$(mktemp -d)"
  cd "${COMPILE_TEMP_DIR}/" || exit 1
  for COMPILE_DEP_URL in "${USBFLUXD_COMPILE_DEP_URLS[@]}"; do
    COMPILE_DEP_NAME="$(basename "${COMPILE_DEP_URL}")"
    git clone --quiet "${COMPILE_DEP_URL}" "${COMPILE_DEP_NAME}"
    cd "${COMPILE_TEMP_DIR}/${COMPILE_DEP_NAME}/" || exit 1
    ./autogen.sh > /dev/null 2>&1
    make --jobs "$(nproc)" 2>&1 | grep 'Making all in ' || make --jobs "$(nproc)"
    sudo make install | grep '/usr/bin/install '
    cd "${COMPILE_TEMP_DIR}/" || exit 1
    rm -rf "${COMPILE_DEP_NAME:?}/"
  done
  for EXPECTED_BINARY in "${USBFLUXD_EXPECTED_BINARIES[@]}"; do
    if ! command -v "${EXPECTED_BINARY}" > /dev/null; then
      throw_error "Failed to install ${EXPECTED_BINARY}."
    fi
  done
  log_info 'Installed usbfluxd and dependencies.'
  cd "${HOME}/" || exit 1
  rm -rf "${COMPILE_TEMP_DIR:?}/"
}

connect_to_vpn_for_instance()
{
  # recommend to run this function with a <= 1 minute timeout
  local INSTANCE_ID="${1:?}"
  local OVPN_CONFIG_PATH="${2:?}"
  local INSTANCE_SERVICES_IP
  INSTANCE_SERVICES_IP="$(get_instance_services_ip "${INSTANCE_ID}")"

  if ! command -v openvpn > /dev/null; then
    log_warn 'Attempting to install openvpn dependency.'
    install_openvpn_dependencies
  fi

  save_vpn_config_to_local_path "${INSTANCE_ID}" "${OVPN_CONFIG_PATH}"
  log_info 'Connecting to Corellium project VPN.'
  sudo openvpn --config "${OVPN_CONFIG_PATH}" &
  log_info 'Connected to Corellium project VPN.'

  # Wait for the tunnel to establish, find the VPN IPv4 address, and test the connection
  until ip addr show tap0 > /dev/null 2>&1; do sleep 0.1; done
  log_info 'Found the project VPN tap0 interface.'
  local INSTANCE_VPN_IP
  INSTANCE_VPN_IP="$(ip addr show tap0 | grep 'inet ' | awk '{print $2}' | cut -d'/' -f1)"
  until ping -c1 "${INSTANCE_VPN_IP}"; do sleep 0.1; done
  log_info 'Successful ping to the project VPN IP.'
  until ping -c1 "${INSTANCE_SERVICES_IP}"; do sleep 0.1; done
  log_info 'Successful ping to the instance services IP.'
}

connect_to_instance()
{
  local INSTANCE_ID="${1:?}"
  local INSTANCE_FLAVOR
  INSTANCE_FLAVOR="${2:-"$(get_instance_flavor "${INSTANCE_ID}")"}"
  case "${INSTANCE_FLAVOR}" in
    ranchu)
      connect_with_adb "${INSTANCE_ID}"
      ;;
    ipad* | iphone*)
      [ "$(uname -s)" = 'Darwin' ] &&
        export PATH="/Applications/USBFlux.app/Contents/Resources:${PATH}"
      run_usbfluxd_and_dependencies
      add_instance_to_usbfluxd_and_verify "${INSTANCE_ID}"
      verify_usbflux_connection "${INSTANCE_ID}"
      ;;
    *)
      throw_error "Unknown flavor type ${INSTANCE_FLAVOR}."
      ;;
  esac
}

connect_with_adb()
{
  local INSTANCE_ID="${1:?}"
  local INSTANCE_SERVICES_IP
  INSTANCE_SERVICES_IP="$(get_instance_services_ip "${INSTANCE_ID}")"
  local ADB_CONNECT_PORT='5001'
  local ADB_CONNECT_SOCKET="${INSTANCE_SERVICES_IP}:${ADB_CONNECT_PORT}"

  ensure_adb_dependency
  is_services_ip_conneted_with_adb "${INSTANCE_SERVICES_IP}" && {
    log_info "ADB is already connected with ${INSTANCE_SERVICES_IP}."
    return
  }

  log_info "Connecting over adb to ${INSTANCE_SERVICES_IP}."
  adb connect "${ADB_CONNECT_SOCKET}"
  log_info "Connected over adb to ${INSTANCE_SERVICES_IP}."
  log_info 'Finding connected adb device.'
  is_services_ip_conneted_with_adb "${INSTANCE_SERVICES_IP}" || {
    adb devices -l
    throw_error "Unable to connect to ${INSTANCE_ID} at ${ADB_CONNECT_SOCKET}."
  }
  log_info 'Found connected adb device.'
}

disconnect_from_instance()
{
  local INSTANCE_ID="${1:?}"
  local INSTANCE_FLAVOR
  INSTANCE_FLAVOR="${2:-"$(get_instance_flavor "${INSTANCE_ID}")"}"
  case "${INSTANCE_FLAVOR}" in
    ranchu)
      disconnect_with_adb "${INSTANCE_ID}"
      ;;
    ipad* | iphone*)
      [ "$(uname -s)" = 'Darwin' ] &&
        export PATH="/Applications/USBFlux.app/Contents/Resources:${PATH}"
      delete_instance_from_usbfluxd "${INSTANCE_ID}"
      ;;
    *)
      throw_error "Unknown flavor type ${INSTANCE_FLAVOR}."
      ;;
  esac
}

disconnect_with_adb()
{
  local INSTANCE_ID="${1:?}"
  local INSTANCE_SERVICES_IP
  INSTANCE_SERVICES_IP="$(get_instance_services_ip "${INSTANCE_ID}")"
  local ADB_CONNECT_PORT='5001'
  local ADB_CONNECT_SOCKET="${INSTANCE_SERVICES_IP}:${ADB_CONNECT_PORT}"

  ensure_adb_dependency
  is_services_ip_conneted_with_adb "${INSTANCE_SERVICES_IP}" || {
    log_info "ADB is already disconnected from ${INSTANCE_SERVICES_IP}."
    return
  }

  log_info "Disconnecting over adb from ${INSTANCE_SERVICES_IP}."
  adb disconnect "${ADB_CONNECT_SOCKET}"
  log_info "Disconnected over adb from ${INSTANCE_SERVICES_IP}."
  log_info 'Looking for lingering adb connection.'
  is_services_ip_conneted_with_adb "${INSTANCE_SERVICES_IP}" && {
    adb devices -l
    throw_error "Unable to disconnect from ${INSTANCE_ID} at ${ADB_CONNECT_SOCKET}."
  }
  log_info "Found no connected adb device at ${INSTANCE_SERVICES_IP}."
}

is_services_ip_conneted_with_adb()
{
  local INSTANCE_SERVICES_IP="$1"
  local ADB_CONNECT_PORT='5001'
  local ADB_CONNECT_SOCKET="${INSTANCE_SERVICES_IP}:${ADB_CONNECT_PORT}"

  ensure_adb_dependency
  if adb devices -l | grep -q "${ADB_CONNECT_SOCKET}"; then
    return 0
  else
    return 1
  fi
}

run_usbfluxd_and_dependencies()
{
  if ! command -v usbfluxd > /dev/null; then
    throw_error 'Cannot find usbfluxd in local environment PATH.'
  fi
  case "$(uname -s)" in
    Darwin)
      if pgrep -x "usbfluxd" > /dev/null; then
        log_info 'Found usbfluxd process already running.'
      else
        log_info 'Starting usbfluxd.'
        /Applications/USBFlux.app/Contents/Resources/usbfluxd -f &
        log_info 'Started usbfluxd.'
      fi
      ;;
    Linux)
      log_info 'Starting usbmuxd service.'
      sudo systemctl start usbmuxd
      sudo systemctl status usbmuxd
      log_info 'Started usbmuxd service.'
      log_info 'Starting avahi-daemon.'
      sudo avahi-daemon &
      log_info 'Started avahi-daemon.'
      log_info 'Starting usbfluxd.'
      sudo usbfluxd -f -n &
      log_info 'Started usbfluxd.'
      ;;
    *)
      throw_error "Cannot run usbmuxd. Unknown kernel type."
      ;;
  esac
}

add_instance_to_usbfluxd_and_verify()
{
  local INSTANCE_ID="${1:?}"
  local USBFLUXD_PORT='5000'
  local INSTANCE_SERVICES_IP INSTANCE_UDID INSTANCE_USBFLUXD_SOCKET
  INSTANCE_SERVICES_IP="$(get_instance_services_ip "${INSTANCE_ID}")"
  INSTANCE_UDID="$(get_instance_udid "${INSTANCE_ID}")"
  INSTANCE_USBFLUXD_SOCKET="${INSTANCE_SERVICES_IP}:${USBFLUXD_PORT}"
  command -v usbfluxctl > /dev/null ||
    throw_error 'Cannot find usbfluxctl in local environment PATH.'
  if is_udid_listed_on_idevice_id "${INSTANCE_UDID}"; then
    log_info "Device ${INSTANCE_UDID} is already listed on idevice_id."
  else
    log_info "Adding device ${INSTANCE_USBFLUXD_SOCKET} to usbfluxd via usbfluxctl."
    usbfluxctl add "${INSTANCE_USBFLUXD_SOCKET}"
    log_info "Added device at ${INSTANCE_USBFLUXD_SOCKET} to usbfluxd via usbfluxctl."
    log_info "Verifying device at ${INSTANCE_UDID} via idevice_id."
    sleep_until_udid_listed_on_idevice_id "${INSTANCE_UDID}"
    log_info "Verified device at ${INSTANCE_USBFLUXD_SOCKET} via idevice_id."
  fi
}

is_udid_listed_on_idevice_id()
{
  local INSTANCE_UDID="${1:?}"
  idevice_id "${INSTANCE_UDID}"
}

sleep_until_udid_listed_on_idevice_id()
{
  local INSTANCE_UDID="${1:?}"
  command -v usbfluxctl > /dev/null ||
    throw_error 'Cannot find usbfluxctl in local environment PATH.'
  until idevice_id "${INSTANCE_UDID}"; do sleep 0.1; done
}

sleep_while_udid_listed_on_idevice_id()
{
  local INSTANCE_UDID="${1:?}"
  command -v usbfluxctl > /dev/null ||
    throw_error 'Cannot find usbfluxctl in local environment PATH.'
  while idevice_id "${INSTANCE_UDID}"; do sleep 0.1; done
}

delete_instance_from_usbfluxd()
{
  local INSTANCE_ID="${1:?}"
  local USBFLUXD_PORT='5000'
  local INSTANCE_SERVICES_IP INSTANCE_UDID INSTANCE_USBFLUXD_SOCKET
  INSTANCE_SERVICES_IP="$(get_instance_services_ip "${INSTANCE_ID}")"
  INSTANCE_UDID="$(get_instance_udid "${INSTANCE_ID}")"
  INSTANCE_USBFLUXD_SOCKET="${INSTANCE_SERVICES_IP}:${USBFLUXD_PORT}"
  command -v usbfluxctl > /dev/null ||
    throw_error 'Cannot find usbfluxctl in local environment PATH.'
  log_info "Removing device at ${INSTANCE_USBFLUXD_SOCKET} from usbfluxd via usbfluxctl."
  usbfluxctl del "${INSTANCE_USBFLUXD_SOCKET}"
  log_info "Removed device at ${INSTANCE_USBFLUXD_SOCKET} from usbfluxd via usbfluxctl."
  log_info "Verifying no device at ${INSTANCE_UDID} via idevice_id."
  sleep_while_udid_listed_on_idevice_id "${INSTANCE_UDID}"
  log_info "Verified no device at ${INSTANCE_UDID} via idevice_id."
}

verify_usbflux_connection()
{
  local INSTANCE_ID="${1:?}"
  local INSTANCE_UDID
  for binary_name in idevice_id idevicepair; do
    command -v "${binary_name}" > /dev/null ||
      throw_error "Cannot find the '${binary_name}' binary. Please install using apt (Ubuntu) or brew (macOS)."
  done
  INSTANCE_UDID="$(get_instance_udid "${INSTANCE_ID}")"
  log_info 'Checking for usb connection with idevice_id.'
  until is_udid_listed_on_idevice_id "${INSTANCE_UDID}"; do sleep 0.1; done
  log_info 'Found usb connection with idevice_id.'
  log_info 'Pairing to Corellium device with idevicepair.'
  until idevicepair --udid "${INSTANCE_UDID}" pair; do sleep 1; done
  log_info 'Paired to Corellium device with idevicepair.'
  log_info 'Validing pairing to Corellium device with idevicepair.'
  idevicepair --udid "${INSTANCE_UDID}" validate ||
    throw_error 'Failed to validate that device is paired to host.'
  log_info 'Validated pairing to Corellium device with idevicepair.'
}

is_app_running_on_instance()
{
  local INSTANCE_ID="${1:?}"
  local APP_PACKAGE_NAME="${2:?}"
  local PROJECT_ID APP_STATUS_JSON_RESPONSE APP_RUNNING_STATUS
  PROJECT_ID="$(get_project_from_instance_id "${INSTANCE_ID}")"

  APP_STATUS_JSON_RESPONSE="$(corellium instance apps \
    --instance "${INSTANCE_ID}" \
    --project "${PROJECT_ID}")" || {
    log_warn 'Failed to check app status. Retrying.'
    APP_STATUS_JSON_RESPONSE="$(corellium instance apps \
      --instance "${INSTANCE_ID}" \
      --project "${PROJECT_ID}")" ||
      throw_error 'Failed to check app status again.'
  }

  APP_RUNNING_STATUS="$(echo "${APP_STATUS_JSON_RESPONSE}" |
    jq -r \
      --arg app_package_name "${APP_PACKAGE_NAME}" \
      '.[] | select(.bundleID == $app_package_name) | .running')" ||
    throw_error 'Failed to parse app status JSON response.'

  if [ "${APP_RUNNING_STATUS}" = 'true' ]; then
    return 0
  else
    return 1
  fi
}

wait_until_app_is_running_on_instance()
{
  local INSTANCE_ID="${1:?}"
  local APP_PACKAGE_NAME="${2:?}"
  until is_app_running_on_instance "${INSTANCE_ID}" "${APP_PACKAGE_NAME}"; do
    sleep 1
  done
}

ensure_app_is_running_on_instance()
{
  local INSTANCE_ID="${1:?}"
  local APP_PACKAGE_NAME="${2:?}"
  is_app_running_on_instance "${INSTANCE_ID}" "${APP_PACKAGE_NAME}" ||
    throw_error "${APP_PACKAGE_NAME} is not running on instance ${INSTANCE_ID}."
}

remote_code_execution_with_adb()
{
  local TARGET_SERVICES_IP="${1:?}"
  local COMMAND_TO_EXECUTE="${2:?}"
  local TARGET_ADB_PORT='5001'
  local TARGET_ADB_SOCKET="${TARGET_SERVICES_IP}:${TARGET_ADB_PORT}"
  log_info "Executing ${COMMAND_TO_EXECUTE} on device at ${TARGET_SERVICES_IP}."
  is_services_ip_conneted_with_adb "${TARGET_SERVICES_IP}" ||
    throw_error "Cannot find adb connection to ${TARGET_SERVICES_IP}."
  adb -s "${TARGET_ADB_SOCKET}" shell su root "${COMMAND_TO_EXECUTE}" ||
    throw_error 'Failed to execute remote command with ADB.'
}

# shellcheck disable=SC2029
remote_code_execution_with_ssh()
{
  local TARGET_SERVICES_IP="${1:?}"
  local COMMAND_TO_EXECUTE="${2:?}"
  log_info "Executing ${COMMAND_TO_EXECUTE} on device at ${TARGET_SERVICES_IP}."
  # TODO need to handle authentication with either password or project SSH key
  ssh "root@${TARGET_SERVICES_IP}" "${COMMAND_TO_EXECUTE}" ||
    throw_error 'Failed to execute remote command with SSH.'
}
