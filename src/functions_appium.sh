#!/bin/bash
#
# Define reusable functions for Corellium with Appium

install_appium_server_and_dependencies()
{
  log_info 'Installing appium and dependencies.'
  sudo apt-get -qq update
  sudo apt-get -qq install --assume-yes --no-install-recommends libusb-dev
  python3 -m pip install -U Appium-Python-Client pymobiledevice3
  npm install --location=global appium
  appium driver install uiautomator2
  appium driver install xcuitest
  log_info 'Installed appium and dependencies.'
}

install_appium_runner_ios()
{
  local INSTANCE_ID="${1:?}"
  local APPIUM_RUNNER_IOS_URL="https://www.corellium.com/hubfs/Blog%20Attachments/WebDriverAgentRunner-Runner.ipa"
  local APPIUM_RUNNER_IOS_BUNDLE_ID='org.appium.WebDriverAgentRunner.xctrunner'
  kill_app "${INSTANCE_ID}" "${APPIUM_RUNNER_IOS_BUNDLE_ID}"
  install_app_from_url "${INSTANCE_ID}" "${APPIUM_RUNNER_IOS_URL}"
}

launch_appium_runner_ios()
{
  local INSTANCE_ID="${1:?}"
  local APPIUM_RUNNER_IOS_BUNDLE_ID='org.appium.WebDriverAgentRunner.xctrunner'
  local PROJECT_ID
  PROJECT_ID="$(get_project_from_instance_id "${INSTANCE_ID}")"
  kill_app "${INSTANCE_ID}" "${APPIUM_RUNNER_IOS_BUNDLE_ID}"
  log_info "Launching app ${APPIUM_RUNNER_IOS_BUNDLE_ID}."
  if corellium apps open \
    --instance "${INSTANCE_ID}" \
    --project "${PROJECT_ID}" \
    --bundle "${APPIUM_RUNNER_IOS_BUNDLE_ID}" > /dev/null; then
    log_info "Launched app ${APPIUM_RUNNER_IOS_BUNDLE_ID}."
  else
    log_error "Failed to launch app ${APPIUM_RUNNER_IOS_BUNDLE_ID}."
    exit 1
  fi
}

run_appium_server()
{
  [ -z "${ANDROID_HOME:-}" ] && [ -z "${ANDROID_SDK_ROOT:-}" ] && {
    log_error 'Neither ANDROID_HOME nor ANDROID_SDK_ROOT environment variable is set.'
    exit 1
  }
  local APPIUM_SERVER_IP='127.0.0.1'
  local APPIUM_SERVER_PORT='4723'
  local APPIUM_SERVER_SOCKET="${APPIUM_SERVER_IP:?}:${APPIUM_SERVER_PORT}"
  local APPIUM_SERVER_STATUS_URL="http://${APPIUM_SERVER_SOCKET}/status"
  if ! command -v appium > /dev/null; then
    log_error 'Cannot find appium in PATH.'
    exit 1
  elif curl --silent --max-time 2 "${APPIUM_SERVER_STATUS_URL}"; then
    log_info "Found a healthy appium server at ${APPIUM_SERVER_SOCKET}."
  elif lsof -i :"${APPIUM_SERVER_PORT}"; then
    log_error "Cannot find a healthy appium server, but port ${APPIUM_SERVER_PORT} is being used."
    exit 1
  else
    log_info 'Starting appium server.'
    appium --config data/config/appium_server.json &
    until curl --silent "${APPIUM_SERVER_STATUS_URL}" |
      jq -e '.value.ready == true' > /dev/null; do sleep 0.1; done
    log_info 'Started appium server.'
  fi
}

open_appium_session()
{
  local INSTANCE_ID="${1:?}"
  local APP_PACKAGE_NAME="${2:?}"
  local APP_ACTIVITY_NAME="${3:?}"
  local DEFAULT_APPIUM_PORT='4723'
  local DEFAULT_ADB_PORT='5001'
  local INSTANCE_SERVICES_IP APPIUM_SESSION_JSON_PAYLOAD OPEN_APPIUM_SESSION_JSON_RESPONSE OPENED_SESSION_ID
  INSTANCE_SERVICES_IP="$(get_instance_services_ip "${INSTANCE_ID}")"

  APPIUM_SESSION_JSON_PAYLOAD=$(
    cat << EOF
{
  "capabilities": {
    "alwaysMatch": {
      "platformName": "Android",
      "appium:automationName": "UiAutomator2",
      "appium:udid": "${INSTANCE_SERVICES_IP}:${DEFAULT_ADB_PORT}",
      "appium:appPackage": "${APP_PACKAGE_NAME}",
      "appium:appActivity": "${APP_ACTIVITY_NAME}",
      "appium:adbExecTimeout": 40000
    },
    "firstMatch": [{}]
  }
}
EOF
  )

  OPEN_APPIUM_SESSION_JSON_RESPONSE="$(curl --silent --retry 5 \
    -X POST "http://127.0.0.1:${DEFAULT_APPIUM_PORT}/session" \
    -H "Content-Type: application/json" \
    -d "${APPIUM_SESSION_JSON_PAYLOAD}")" || {
    log_error 'Failed to open appium session.'
    exit 1
  }
  OPENED_SESSION_ID="$(echo "${OPEN_APPIUM_SESSION_JSON_RESPONSE}" | jq -r '.value.sessionId')" || {
    log_error 'Failed to parse open appium session JSON response.'
    exit 1
  }
  if [ -z "${OPENED_SESSION_ID}" ] || [ "${OPENED_SESSION_ID}" = 'null' ]; then
    echo "${OPEN_APPIUM_SESSION_JSON_RESPONSE}" >&2
    log_error 'Opened a null Appium session.'
    exit 1
  fi
  echo "${OPENED_SESSION_ID}"
}

open_appium_session_ios()
{
  local INSTANCE_ID="${1:?}"
  local APP_PACKAGE_NAME="${2:?}"
  local DEFAULT_APPIUM_PORT='4723'
  local DEFAULT_APPIUM_RUNNER_PORT='8100'
  local INSTANCE_UDID INSTANCE_SERVICES_IP APPIUM_RUNNER_JSON_RESPONSE
  local APPIUM_SESSION_JSON_PAYLOAD OPEN_APPIUM_SESSION_JSON_RESPONSE OPENED_SESSION_ID
  INSTANCE_UDID="$(get_instance_udid "${INSTANCE_ID}")"
  INSTANCE_UDID_NO_HYPENS="${INSTANCE_UDID//-/}"
  INSTANCE_SERVICES_IP="$(get_instance_services_ip "${INSTANCE_ID}")"
  local APPIUM_RUNNER_SOCKET="${INSTANCE_SERVICES_IP}:${DEFAULT_APPIUM_RUNNER_PORT}"

  log_info "Confirming appium runner is active on instance at ${INSTANCE_SERVICES_IP}."
  APPIUM_RUNNER_JSON_RESPONSE="$(curl --silent --retry 5 "http://${APPIUM_RUNNER_SOCKET}/status")" || {
    log_error 'Failed to check appium runner status.'
    exit 1
  }
  echo "${APPIUM_RUNNER_JSON_RESPONSE}" | jq -e '.value.ready == true' > /dev/null || {
    log_error 'Bad status response from appium runner'
    exit 1
  }
  log_info "Confirmed appium runner is active at instance ${INSTANCE_SERVICES_IP}."

  APPIUM_SESSION_JSON_PAYLOAD=$(
    cat << EOF
{
  "capabilities": {
    "alwaysMatch": {
      "platformName": "iOS",
      "appium:automationName": "xcuitest",
      "appium:udid": "${INSTANCE_UDID_NO_HYPENS}",
      "appium:bundleId": "${APP_PACKAGE_NAME}",
      "appium:showXcodeLog": true
    },
    "firstMatch": [{}]
  }
}
EOF
  )

  OPEN_APPIUM_SESSION_JSON_RESPONSE="$(curl --silent --retry 5 \
    -X POST "http://127.0.0.1:${DEFAULT_APPIUM_PORT}/session" \
    -H "Content-Type: application/json" \
    -d "${APPIUM_SESSION_JSON_PAYLOAD}")" || {
    log_error 'Failed to open appium session.'
    exit 1
  }
  OPENED_SESSION_ID="$(echo "${OPEN_APPIUM_SESSION_JSON_RESPONSE}" | jq -r '.value.sessionId')" || {
    log_error 'Failed to parse open appium session JSON response.'
    exit 1
  }
  if [ -z "${OPENED_SESSION_ID}" ] || [ "${OPENED_SESSION_ID}" = 'null' ]; then
    echo "${OPEN_APPIUM_SESSION_JSON_RESPONSE}" >&2
    log_error 'Opened a null Appium session.'
    exit 1
  fi
  echo "${OPENED_SESSION_ID}"
}

close_appium_session()
{
  local SESSION_ID="${1:?}"
  local DEFAULT_APPIUM_PORT='4723'
  local APPIUM_API_SESSION_URL="http://127.0.0.1:${DEFAULT_APPIUM_PORT}/session/${SESSION_ID}"

  curl --silent -X DELETE "${APPIUM_API_SESSION_URL}" \
    -H "Content-Type: application/json" > /dev/null || {
    log_error 'Failed to close session.'
    exit 1
  }

  # Verify that the session ID is now invalid
  local GET_APPIUM_SESSION_JSON_RESPONSE
  GET_APPIUM_SESSION_JSON_RESPONSE="$(curl --silent -X GET "${APPIUM_API_SESSION_URL}/appium/capabilities")"

  if ! printf '%s' "${GET_APPIUM_SESSION_JSON_RESPONSE}" | jq -e '.value.error == "invalid session id"' > /dev/null; then
    echo "${GET_APPIUM_SESSION_JSON_RESPONSE}"
    log_error "Appium session ${SESSION_ID} is still valid after close."
    exit 1
  fi
}

run_appium_interactions_cafe()
{
  local INSTANCE_ID="${1:?}"
  local INSTANCE_FLAVOR
  INSTANCE_FLAVOR="$(get_instance_flavor "${INSTANCE_ID}")"
  case "${INSTANCE_FLAVOR}" in
    ipad* | iphone*)
      run_appium_interactions_cafe_ios "${INSTANCE_ID}"
      ;;
    ranchu)
      run_appium_interactions_cafe_android "${INSTANCE_ID}"
      ;;
    *)
      log_warn 'Unknown hardware type. Skipping app interactions.'
      ;;
  esac
}

run_appium_interactions_cafe_android()
{
  local INSTANCE_ID="${1:?}"
  local INSTANCE_SERVICES_IP APPIUM_SESSION_JSON_PAYLOAD
  INSTANCE_SERVICES_IP="$(get_instance_services_ip "${INSTANCE_ID}")"
  log_info 'Starting Appium interactions.'
  PYTHONUNBUFFERED=1 python3 src/util/appium_interactions/cafe_android/complete_flow.py "${INSTANCE_SERVICES_IP}"
  log_info 'Finished Appium interactions.'
}

run_appium_interactions_cafe_ios()
{
  # local INSTANCE_ID="${1:?}"
  # local INSTANCE_UDID
  # INSTANCE_UDID="$(get_instance_udid "${INSTANCE_ID}")"
  # log_info 'Starting automated Appium interactions.'
  # PYTHONUNBUFFERED=1 python3 src/util/appium_interactions_cafe_ios.py "${INSTANCE_UDID}"
  # log_info 'Finished automated Appium interactions.'
  local TEMP_WORKAROUND_SLEEP_TIME='20'
  log_warn 'Skipping Appium interactions on iOS for now.'
  log_warn "Pausing for ${TEMP_WORKAROUND_SLEEP_TIME} seconds to simulate interactions."
  sleep "${TEMP_WORKAROUND_SLEEP_TIME}"
  log_warn "Paused for ${TEMP_WORKAROUND_SLEEP_TIME} seconds to simulate interactions."
}

run_appium_interactions_template_android()
{
  local INSTANCE_ID="${1:?}"
  local INSTANCE_SERVICES_IP APPIUM_SESSION_JSON_PAYLOAD
  INSTANCE_SERVICES_IP="$(get_instance_services_ip "${INSTANCE_ID}")"
  log_info 'Starting automated Appium interactions.'
  python3 src/util/appium_interactions_template_android.py "${INSTANCE_SERVICES_IP}"
  log_info 'Finished automated Appium interactions.'
}
